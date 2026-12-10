import CMPV
import Foundation
import Observation
import os

public struct MPVError: Error, CustomStringConvertible, Sendable {
    public let code: Int32
    public let context: String

    public init(code: Int32, context: String) {
        self.code = code
        self.context = context
    }

    public var description: String {
        "\(context): \(String(cString: mpv_error_string(code)))"
    }

    static func check(_ code: Int32, _ context: @autoclosure () -> String) throws {
        if code < 0 { throw MPVError(code: code, context: context()) }
    }
}

/// libmpv's client API is thread-safe; this wrapper only lets the pointer cross isolation domains.
final class MPVHandle: @unchecked Sendable {
    let raw: OpaquePointer
    init(_ raw: OpaquePointer) { self.raw = raw }
}

/// Drains mpv events on a background queue and forwards them in batches to the main actor.
private final class EventPump: @unchecked Sendable {
    let handle: MPVHandle
    let queue = DispatchQueue(label: "murah.mpv.events", qos: .userInitiated)
    let sink: @MainActor @Sendable ([MPVEvent]) -> Void

    init(handle: MPVHandle, sink: @escaping @MainActor @Sendable ([MPVEvent]) -> Void) {
        self.handle = handle
        self.sink = sink
    }

    /// Lives outside the main actor so the callback closures are not inferred as main-actor isolated.
    func start() {
        mpv_set_wakeup_callback(handle.raw, { ctx in
            let pump = Unmanaged<EventPump>.fromOpaque(ctx!).takeUnretainedValue()
            pump.queue.async { pump.drain() }
        }, Unmanaged.passRetained(self).toOpaque())
    }

    private static let log = Logger(subsystem: "com.chudlori.murahplayer", category: "mpv")
    private var isPaused = false
    private var isSeeking = false
    private var lastTime: Double?

    func drain() {
        var batch: [MPVEvent] = []
        while let event = mpv_wait_event(handle.raw, 0)?.pointee, event.event_id != MPV_EVENT_NONE {
            if let decoded = MPVEvent(event), keep(decoded) { batch.append(decoded) }
            if event.event_id == MPV_EVENT_SHUTDOWN { break }
        }
        guard !batch.isEmpty else { return }
        let sink = self.sink
        DispatchQueue.main.async { MainActor.assumeIsolated { sink(batch) } }
    }

    /// Logs mpv warnings, and drops sub-0.2 s time-pos steps while playing since time-pos fires every frame.
    private func keep(_ event: MPVEvent) -> Bool {
        switch event {
        case .log(let level, let prefix, let text):
            Self.log.warning("\(level, privacy: .public) \(prefix, privacy: .public): \(text, privacy: .private)")
            return false
        case .propertyChange(_, "pause", let value):
            isPaused = value.bool ?? false
        case .propertyChange(_, "seeking", let value):
            isSeeking = value.bool ?? false
        case .propertyChange(_, "time-pos", let value):
            guard let time = value.double else { return true }
            if !isPaused, !isSeeking, let lastTime, abs(time - lastTime) < 0.2 { return false }
            lastTime = time
        default:
            break
        }
        return true
    }
}

/// Token returned by `observe` and `onEvent`; pass it back to stop receiving callbacks.
public struct MPVSubscription: Hashable, Sendable {
    let id: UInt64
}

/// Owns one mpv instance. All state is published on the main actor for SwiftUI/AppKit.
@MainActor
@Observable
public final class MPVController {
    public private(set) var path: String?
    public private(set) var mediaTitle: String?
    public private(set) var duration: Double = 0
    public private(set) var position: Double = 0
    public private(set) var isPaused = false
    public private(set) var isIdle = true
    public private(set) var isSeeking = false
    public private(set) var volume: Double = 100
    public private(set) var isMuted = false
    public private(set) var speed: Double = 1
    public private(set) var tracks: [MPVTrack] = []
    public private(set) var lastEndReason: MPVEvent.EndReason?

    @ObservationIgnored let handle: MPVHandle
    @ObservationIgnored private var pump: EventPump!
    @ObservationIgnored private var propertyHandlers: [UInt64: @MainActor (MPVNode) -> Void] = [:]
    @ObservationIgnored private var eventHandlers: [UInt64: @MainActor (MPVEvent) -> Void] = [:]
    @ObservationIgnored private var nextID: UInt64 = 1
    @ObservationIgnored private var renderer: MPVOpenGLRenderer?
    @ObservationIgnored public private(set) var isShutDown = false

    /// Defaults for an embedded player: no user config, no Lua scripts, no network helpers.
    public static let defaultOptions: [(String, String)] = [
        ("vo", "libmpv"),
        ("hwdec", "auto-safe"),
        ("keep-open", "yes"),
        ("idle", "yes"),
        ("config", "no"),
        ("terminal", "no"),
        ("input-default-bindings", "no"),
        ("input-vo-keyboard", "no"),
        ("input-media-keys", "no"),
        ("osc", "no"),
        ("load-scripts", "no"),
        ("ytdl", "no"),
        ("load-stats-overlay", "no"),
        ("load-console", "no"),
        ("load-auto-profiles", "no"),
        ("load-select", "no"),
        ("load-positioning", "no"),
        ("load-commands", "no"),
        ("load-context-menu", "no"),
        ("sub-auto", "fuzzy"),
        ("audio-file-auto", "no"),
        ("screenshot-directory", "~~desktop/"),
        // Playlists and reference files inside media could otherwise point mpv at network URLs.
        ("access-references", "no"),
    ]

    /// `overrides` replace or extend `defaultOptions`, e.g. `["vo": "null"]` for headless tests.
    public init(overrides: [String: String] = [:]) throws {
        guard let raw = mpv_create() else { throw MPVError(code: MPV_ERROR_NOMEM.rawValue, context: "mpv_create") }
        handle = MPVHandle(raw)
        var options = Self.defaultOptions.filter { overrides[$0.0] == nil }
        options += overrides.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
        do {
            for (name, value) in options {
                try MPVError.check(mpv_set_option_string(raw, name, value), "option \(name)=\(value)")
            }
            try MPVError.check(mpv_initialize(raw), "mpv_initialize")
            try MPVError.check(mpv_request_log_messages(raw, "warn"), "mpv_request_log_messages")
        } catch {
            mpv_terminate_destroy(raw)
            throw error
        }

        pump = EventPump(handle: handle) { [weak self] events in self?.dispatch(events) }
        pump.start()

        observeBuiltins()
    }

    // MARK: Commands and properties

    public func command(_ args: [String]) throws {
        try checkRunning()
        try withCStringArray(args) { argv in
            try MPVError.check(mpv_command(handle.raw, argv), "command \(args.first ?? "")")
        }
    }

    public func command(_ args: String...) throws { try command(args) }

    public func setProperty(_ name: String, _ value: String) throws {
        try checkRunning()
        try MPVError.check(mpv_set_property_string(handle.raw, name, value), "set \(name)")
    }

    public func setProperty(_ name: String, _ value: Double) throws {
        try checkRunning()
        var v = value
        try MPVError.check(mpv_set_property(handle.raw, name, MPV_FORMAT_DOUBLE, &v), "set \(name)")
    }

    public func setProperty(_ name: String, _ value: Bool) throws {
        try checkRunning()
        var v: Int32 = value ? 1 : 0
        try MPVError.check(mpv_set_property(handle.raw, name, MPV_FORMAT_FLAG, &v), "set \(name)")
    }

    public func setProperty(_ name: String, _ value: Int) throws {
        try checkRunning()
        var v = Int64(value)
        try MPVError.check(mpv_set_property(handle.raw, name, MPV_FORMAT_INT64, &v), "set \(name)")
    }

    /// Returns nil when the property is unavailable (e.g. `duration` before a file is loaded).
    public func property(_ name: String) -> MPVNode? {
        guard !isShutDown else { return nil }
        var node = mpv_node()
        guard mpv_get_property(handle.raw, name, MPV_FORMAT_NODE, &node) >= 0 else { return nil }
        defer { mpv_free_node_contents(&node) }
        return MPVNode(node)
    }

    /// Calls `handler` on the main actor with the current value and every change.
    @discardableResult
    public func observe(_ name: String, handler: @escaping @MainActor (MPVNode) -> Void) -> MPVSubscription {
        let id = makeID()
        guard !isShutDown else { return MPVSubscription(id: id) }
        propertyHandlers[id] = handler
        mpv_observe_property(handle.raw, id, name, MPV_FORMAT_NODE)
        return MPVSubscription(id: id)
    }

    @discardableResult
    public func onEvent(_ handler: @escaping @MainActor (MPVEvent) -> Void) -> MPVSubscription {
        let id = makeID()
        eventHandlers[id] = handler
        return MPVSubscription(id: id)
    }

    public func cancel(_ subscription: MPVSubscription) {
        if propertyHandlers.removeValue(forKey: subscription.id) != nil, !isShutDown {
            mpv_unobserve_property(handle.raw, subscription.id)
        }
        eventHandlers.removeValue(forKey: subscription.id)
    }

    // MARK: Playback conveniences

    /// `mode` is a loadfile flag such as "replace" or "append-play". `options` become per-file
    /// options (e.g. `["start": "90", "sub-delay": "1.5"]`) that reset when the next file starts.
    public func load(_ url: URL, mode: String = "replace", options: [String: String] = [:]) throws {
        let target = url.isFileURL ? url.path : url.absoluteString
        guard !options.isEmpty else { return try command("loadfile", target, mode) }
        try command("loadfile", target, mode, "-1", Self.encodeOptions(options))
    }

    /// mpv's `%len%value` quoting lets values carry commas and equals signs safely.
    static func encodeOptions(_ options: [String: String]) -> String {
        options.sorted { $0.key < $1.key }
            .map { "\($0.key)=%\($0.value.utf8.count)%\($0.value)" }
            .joined(separator: ",")
    }

    public func togglePause() throws { try setProperty("pause", !isPaused) }

    public func seek(to seconds: Double) throws {
        try command("seek", String(seconds), "absolute+exact")
    }

    public func seek(by seconds: Double) throws {
        try command("seek", String(seconds), "relative")
    }

    public func stop() throws { try command("stop") }

    // MARK: Rendering

    /// Must be called with the target OpenGL context current. The controller frees it on shutdown.
    public func makeOpenGLRenderer(getProcAddress: MPVOpenGLRenderer.GetProcAddress) throws -> MPVOpenGLRenderer {
        let r = try MPVOpenGLRenderer(handle: handle, getProcAddress: getProcAddress)
        renderer = r
        return r
    }

    /// Frees the render context, then destroys mpv. Call before the app exits.
    public func shutdown() {
        guard !isShutDown else { return }
        isShutDown = true
        renderer?.free()
        renderer = nil
        mpv_set_wakeup_callback(handle.raw, nil, nil)
        // Let an in-flight drain finish before the handle is destroyed under it.
        pump.queue.sync {}
        mpv_terminate_destroy(handle.raw)
        propertyHandlers.removeAll()
        eventHandlers.removeAll()
        Unmanaged.passUnretained(pump).release()
    }

    // MARK: Private

    /// The handle is destroyed on shutdown, so later calls must not reach it.
    private func checkRunning() throws {
        if isShutDown { throw MPVError(code: MPV_ERROR_UNINITIALIZED.rawValue, context: "player shut down") }
    }

    private func makeID() -> UInt64 {
        defer { nextID += 1 }
        return nextID
    }

    private func observeBuiltins() {
        observe("path") { [unowned self] in path = $0.string }
        observe("media-title") { [unowned self] in mediaTitle = $0.string }
        observe("duration") { [unowned self] in duration = $0.double ?? 0 }
        observe("time-pos") { [unowned self] in position = $0.double ?? 0 }
        observe("pause") { [unowned self] in isPaused = $0.bool ?? false }
        observe("idle-active") { [unowned self] in isIdle = $0.bool ?? true }
        observe("seeking") { [unowned self] in isSeeking = $0.bool ?? false }
        observe("volume") { [unowned self] in volume = $0.double ?? 100 }
        observe("mute") { [unowned self] in isMuted = $0.bool ?? false }
        observe("speed") { [unowned self] in speed = $0.double ?? 1 }
        observe("track-list") { [unowned self] in tracks = ($0.array ?? []).compactMap(MPVTrack.init(node:)) }
    }

    private func dispatch(_ events: [MPVEvent]) {
        guard !isShutDown else { return }
        for event in events {
            switch event {
            case .propertyChange(let id, _, let value):
                propertyHandlers[id]?(value)
            case .startFile:
                lastEndReason = nil
            case .endFile(let reason, _):
                lastEndReason = reason
            default:
                break
            }
            for handler in eventHandlers.values { handler(event) }
        }
    }
}

private func withCStringArray<R>(_ strings: [String], _ body: (UnsafeMutablePointer<UnsafePointer<CChar>?>) throws -> R) rethrows -> R {
    let duplicates = strings.map { strdup($0) }
    defer { duplicates.forEach { free($0) } }
    var argv: [UnsafePointer<CChar>?] = duplicates.map { UnsafePointer($0) } + [nil]
    return try argv.withUnsafeMutableBufferPointer { try body($0.baseAddress!) }
}
