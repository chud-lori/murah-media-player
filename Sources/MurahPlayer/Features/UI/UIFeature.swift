import AppKit
import MurahCore

/// Package A entry point: controls, OSD, Playback and View menus, window modes and system media.
@MainActor
final class UIFeature: PlayerFeature {
    private let context: PlayerContext
    private let model = ControlsModel()
    private let modes: WindowModes
    private let media: SystemMedia
    private let overlay: PlayerOverlayView
    private var stateItems: [PlayerAction: NSMenuItem] = [:]

    init(context: PlayerContext) {
        self.context = context
        modes = WindowModes(context: context)
        media = SystemMedia(context: context)
        overlay = PlayerOverlayView(context: context, model: model, modes: modes)

        // The View menu carries its own full screen item; tabs make no sense for a player.
        UserDefaults.standard.register(defaults: ["NSFullScreenMenuItemEverywhere": false])
        NSWindow.allowsAutomaticWindowTabbing = false

        let player = context.player
        player.observe("pause") { [model] in
            model.isPaused = $0.bool ?? false
            model.activity()
        }
        player.observe("idle-active") { [model] in
            model.isIdle = $0.bool ?? true
            if model.isIdle { model.thumbnails = nil }
            model.activity()
        }
        player.observe("video-params") { [modes] in modes.videoParamsChanged($0) }
        player.onEvent { [weak self] in if $0 == .fileLoaded { self?.prepareThumbnails() } }
        modes.onChange = { [weak self] in self?.refreshStates() }
    }

    var overlays: [NSView] { [overlay] }

    private(set) lazy var menus: [NSMenuItem] = [
        menu("Playback", [
            [.togglePause],
            [.forward, .back, .jumpForward, .jumpBack],
            [.nextFrame, .previousFrame],
            [.faster, .slower, .normalSpeed],
            [.abLoop, .screenshot],
            [.volumeUp, .volumeDown, .mute],
        ]),
        menu("View", [
            [.fullScreen, .floatOnTop, .miniPlayer],
            [.halfSize, .normalSize, .doubleSize],
        ]),
    ]

    private func menu(_ title: String, _ groups: [[PlayerAction]]) -> NSMenuItem {
        let menu = NSMenu(title: title)
        for (index, group) in groups.enumerated() {
            if index > 0 { menu.addItem(.separator()) }
            for action in group {
                let item = ClosureMenuItem(title: Self.title(action), keyEquivalent: action.shortcut.key) { [weak self] in
                    self?.run(action)
                }
                item.keyEquivalentModifierMask = Self.flags(action.shortcut.modifiers)
                if action == .floatOnTop || action == .miniPlayer { stateItems[action] = item }
                menu.addItem(item)
            }
        }
        return MainMenu.submenu(menu)
    }

    private func run(_ action: PlayerAction) {
        let player = context.player
        switch action {
        case .togglePause: context.perform { try player.togglePause() }
        case .forward: seek(by: 5)
        case .back: seek(by: -5)
        case .jumpForward: seek(by: 30)
        case .jumpBack: seek(by: -30)
        case .nextFrame: context.perform { try player.command("frame-step") }
        case .previousFrame: context.perform { try player.command("frame-back-step") }
        case .faster: setSpeed(player.speed * 1.1)
        case .slower: setSpeed(player.speed / 1.1)
        case .normalSpeed: setSpeed(1)
        case .abLoop: toggleABLoop()
        case .screenshot:
            context.perform {
                try player.command("screenshot")
                context.showOSD("Screenshot saved to Desktop")
            }
        case .volumeUp: setVolume(player.volume + 5)
        case .volumeDown: setVolume(player.volume - 5)
        case .mute:
            context.perform { try player.setProperty("mute", !player.isMuted) }
            context.showOSD(player.isMuted ? "Muted" : "Sound on")
        case .fullScreen: modes.toggleFullScreen()
        case .floatOnTop: modes.toggleFloatOnTop()
        case .miniPlayer: modes.toggleMini()
        case .halfSize: modes.resize(scale: 0.5)
        case .normalSize: modes.resize(scale: 1)
        case .doubleSize: modes.resize(scale: 2)
        }
    }

    private func seek(by seconds: Double) {
        context.perform { try context.player.seek(by: seconds) }
        model.activity()
    }

    private func setSpeed(_ speed: Double) {
        let clamped = min(max((speed * 100).rounded() / 100, 0.25), 4)
        context.perform { try context.player.setProperty("speed", clamped) }
        context.showOSD("Speed \(speedLabel(clamped))")
    }

    private func setVolume(_ volume: Double) {
        let clamped = min(max(volume.rounded(), 0), 100)
        context.perform { try context.player.setProperty("volume", clamped) }
        context.showOSD("Volume \(Int(clamped))%")
    }

    private func toggleABLoop() {
        let player = context.player
        context.perform {
            try player.command("ab-loop")
            let hasStart = player.property("ab-loop-a")?.double != nil
            let hasEnd = player.property("ab-loop-b")?.double != nil
            context.showOSD(hasEnd ? "Looping from A to B" : hasStart ? "Loop start set" : "Loop cleared")
        }
    }

    private func prepareThumbnails() {
        let player = context.player
        guard let path = player.property("path")?.string, FileManager.default.fileExists(atPath: path) else {
            model.thumbnails = nil
            return
        }
        let decoder = ThumbnailDecoder(url: URL(fileURLWithPath: path), width: 256)
        model.thumbnails = ThumbnailProvider(decoder: decoder, duration: player.property("duration")?.double ?? 0)
    }

    private func refreshStates() {
        stateItems[.floatOnTop]?.state = modes.isFloating ? .on : .off
        stateItems[.miniPlayer]?.state = modes.isMini ? .on : .off
    }

    private static func title(_ action: PlayerAction) -> String {
        switch action {
        case .togglePause: "Play or pause"
        case .forward: "Forward 5 seconds"
        case .back: "Back 5 seconds"
        case .jumpForward: "Forward 30 seconds"
        case .jumpBack: "Back 30 seconds"
        case .nextFrame: "Next frame"
        case .previousFrame: "Previous frame"
        case .faster: "Faster"
        case .slower: "Slower"
        case .normalSpeed: "Normal speed"
        case .abLoop: "A-B loop"
        case .screenshot: "Screenshot"
        case .volumeUp: "Volume up"
        case .volumeDown: "Volume down"
        case .mute: "Mute"
        case .fullScreen: "Full screen"
        case .floatOnTop: "Float on top"
        case .miniPlayer: "Mini player"
        case .halfSize: "Half size"
        case .normalSize: "Normal size"
        case .doubleSize: "Double size"
        }
    }

    private static func flags(_ modifiers: KeyShortcut.Modifiers) -> NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if modifiers.contains(.shift) { flags.insert(.shift) }
        if modifiers.contains(.option) { flags.insert(.option) }
        if modifiers.contains(.control) { flags.insert(.control) }
        if modifiers.contains(.command) { flags.insert(.command) }
        return flags
    }
}
