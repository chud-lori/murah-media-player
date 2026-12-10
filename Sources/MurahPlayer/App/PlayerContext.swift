import AppKit
import MurahCore
import Observation

/// A point or range on the timeline drawn by the seek bar (bookmarks, intro, credits).
struct SeekMarker: Identifiable, Equatable {
    enum Kind: Equatable { case bookmark, chapter, intro, credits }

    let id: String
    var kind: Kind
    var start: Double
    var end: Double?
    var label: String
}

/// Shared state between the foundation and the feature packages. Features talk to each other
/// only through this object and `MPVController`, never by referencing each other's types.
@MainActor
@Observable
final class PlayerContext {
    let player: MPVController
    @ObservationIgnored weak var window: NSWindow?

    /// Written by Library (bookmarks, intro/credits) and Subtitles; drawn by the UI seek bar.
    var markers: [SeekMarker] = []

    /// Short on-screen message, e.g. "Subtitle delay +0.5 s". Rendered by the UI package.
    private(set) var osdMessage: String?
    @ObservationIgnored private var osdGeneration = 0

    /// Each provider may return per-file mpv options (resume `start`, remembered `sub-delay`, ...).
    /// Later providers win on key conflicts.
    @ObservationIgnored var loadOptionProviders: [@MainActor (URL) -> [String: String]] = []

    /// Called for files the user opens, before they are loaded.
    @ObservationIgnored var openObservers: [@MainActor ([URL]) -> Void] = []

    /// `sub-add` applies to the current file, so dropped subtitles wait until the new one loads.
    @ObservationIgnored private var pendingSubtitles: [URL] = []

    init(player: MPVController) {
        self.player = player
        player.onEvent { [weak self] event in
            guard let self else { return }
            if case .endFile(.error, let code) = event {
                showOSD(MPVError(code: code, context: "Could not play this file").description, seconds: 4)
            }
            guard event == .fileLoaded, !pendingSubtitles.isEmpty else { return }
            let subtitles = pendingSubtitles
            pendingSubtitles = []
            perform { try subtitles.forEach { try self.player.command("sub-add", $0.path, "select") } }
        }
    }

    static let subtitleExtensions: Set<String> = ["srt", "ass", "ssa", "vtt", "sub"]

    /// Loads the first media URL, queues the rest in mpv's playlist, and adds subtitle files
    /// to the current file.
    func open(_ urls: [URL]) {
        let subtitles = urls.filter { Self.subtitleExtensions.contains($0.pathExtension.lowercased()) }
        let media = urls.filter { !Self.subtitleExtensions.contains($0.pathExtension.lowercased()) }
        if !media.isEmpty { openObservers.forEach { $0(media) } }
        perform {
            for (index, url) in media.enumerated() {
                // Queued files are resumed by their providers when they load, so only the first is read now.
                try player.load(url, mode: index == 0 ? "replace" : "append", options: index == 0 ? options(for: url) : [:])
            }
        }
        if !subtitles.isEmpty {
            if !media.isEmpty {
                pendingSubtitles = subtitles
            } else if player.isIdle {
                showOSD("Open a video before adding subtitles")
            } else {
                perform { try subtitles.forEach { try player.command("sub-add", $0.path, "select") } }
            }
        }
        if let first = media.first { NSDocumentController.shared.noteNewRecentDocumentURL(first) }
    }

    func options(for url: URL) -> [String: String] {
        loadOptionProviders.reduce(into: [:]) { result, provider in
            result.merge(provider(url)) { _, new in new }
        }
    }

    func showOSD(_ message: String, seconds: Double = 1.5) {
        osdGeneration += 1
        let generation = osdGeneration
        osdMessage = message
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if self?.osdGeneration == generation { self?.osdMessage = nil }
        }
    }

    /// Runs an mpv call and reports a failure on screen instead of dropping it.
    func perform(_ action: () throws -> Void) {
        do { try action() } catch { showOSD("\(error)") }
    }
}

/// One feature package's entry point. Each package owns exactly one conforming type and the
/// AppDelegate lists it in `features`; that list is the only shared line packages edit.
@MainActor
protocol PlayerFeature: AnyObject {
    init(context: PlayerContext)
    /// Top-level menus this feature adds to the menu bar, in order.
    var menus: [NSMenuItem] { get }
    /// Views stacked over the video, above the foundation's controls.
    var overlays: [NSView] { get }
}

extension PlayerFeature {
    var menus: [NSMenuItem] { [] }
    var overlays: [NSView] { [] }
}
