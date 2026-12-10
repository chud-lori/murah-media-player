import AppKit
import MurahCore
import UniformTypeIdentifiers

/// Package B entry point: subtitle and audio tracks, delay, styling, auto-sync, night mode.
@MainActor
final class SubtitlesFeature: PlayerFeature {
    private let context: PlayerContext
    private var updaters: [MenuUpdater] = []
    private var syncWork: Task<SyncResult, Error>?
    private var translator: AnyObject?

    private static let preferExternalKey = "preferExternalSubtitles"
    private var prefersExternal: Bool {
        get { UserDefaults.standard.object(forKey: Self.preferExternalKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Self.preferExternalKey) }
    }

    init(context: PlayerContext) {
        self.context = context
        context.player.onEvent { [weak self] event in
            switch event {
            case .startFile: self?.syncWork?.cancel()
            case .fileLoaded: self?.selectExternalSubtitle()
            default: break
            }
        }
        if #available(macOS 15, *) {
            let translator = SubtitleTranslator { [weak context] in context?.showOSD($0, seconds: 4) }
            context.player.observe("sub-text") { translator.show($0.string ?? "") }
            self.translator = translator
        }
    }

    var overlays: [NSView] {
        guard #available(macOS 15, *), let translator = translator as? SubtitleTranslator else { return [] }
        let view = PassthroughHostingView(rootView: TranslatedLine(translator: translator))
        view.frame = NSRect(x: 0, y: 400, width: 960, height: 140)
        view.autoresizingMask = [.width, .minYMargin]
        return [view]
    }

    var menus: [NSMenuItem] { [subtitlesMenu(), audioMenu()] }

    // MARK: Menus

    private func subtitlesMenu() -> NSMenuItem {
        let menu = NSMenu(title: "Subtitles")
        menu.addItem(trackMenu("Subtitle Track", kind: .sub, property: "sid"))
        menu.addItem(ClosureMenuItem(title: "Add Subtitle File...") { [weak self] in self?.addSubtitleFile() })
        menu.addItem(.separator())
        add(menu, "Delay +0.1 s", "x") { [weak self] in self?.adjust("sub-delay", by: 0.1) { String(format: "Subtitle delay %+.1f s", $0) } }
        add(menu, "Delay -0.1 s", "z") { [weak self] in self?.adjust("sub-delay", by: -0.1) { String(format: "Subtitle delay %+.1f s", $0) } }
        add(menu, "Reset Delay", "z", [.shift]) { [weak self] in self?.adjust("sub-delay", to: 0) { _ in "Subtitle delay reset" } }
        let sync = add(menu, "Sync to Audio", "s", [.command, .option]) { [weak self] in self?.toggleSync() }
        menu.addItem(.separator())
        add(menu, "Bigger", "g", [.shift]) { [weak self] in self?.adjust("sub-scale", by: 0.1) { "Subtitle size \(Int(($0 * 100).rounded()))%" } }
        add(menu, "Smaller", "f", [.shift]) { [weak self] in self?.adjust("sub-scale", by: -0.1) { "Subtitle size \(Int(($0 * 100).rounded()))%" } }
        add(menu, "Move Up", "r") { [weak self] in self?.adjust("sub-pos", by: -5) { "Subtitle position \(Int($0))" } }
        add(menu, "Move Down", "r", [.shift]) { [weak self] in self?.adjust("sub-pos", by: 5) { "Subtitle position \(Int($0))" } }
        menu.addItem(.separator())
        let preferExternal = ClosureMenuItem(title: "Prefer Subtitle Files") { [weak self] in
            guard let self else { return }
            prefersExternal.toggle()
            if prefersExternal { selectExternalSubtitle() }
        }
        menu.addItem(preferExternal)
        if #available(macOS 15, *), let translator = translator as? SubtitleTranslator {
            menu.addItem(translateMenu(translator))
        }
        watch(menu) { [weak self] _ in
            guard let self else { return }
            sync.title = syncWork == nil ? "Sync to Audio" : "Cancel Sync"
            preferExternal.state = prefersExternal ? .on : .off
        }
        return MainMenu.submenu(menu)
    }

    private func audioMenu() -> NSMenuItem {
        let menu = NSMenu(title: "Audio")
        menu.addItem(trackMenu("Audio Track", kind: .audio, property: "aid"))
        menu.addItem(.separator())
        add(menu, "Delay +0.1 s", "=", [.control]) { [weak self] in self?.adjust("audio-delay", by: 0.1) { String(format: "Audio delay %+.1f s", $0) } }
        add(menu, "Delay -0.1 s", "-", [.control]) { [weak self] in self?.adjust("audio-delay", by: -0.1) { String(format: "Audio delay %+.1f s", $0) } }
        add(menu, "Reset Delay", "0", [.control]) { [weak self] in self?.adjust("audio-delay", to: 0) { _ in "Audio delay reset" } }
        menu.addItem(.separator())
        let night = add(menu, "Night Mode", "n") { [weak self] in self?.toggleNightMode() }
        watch(menu) { [player = context.player] _ in night.state = NightMode.isOn(player) ? .on : .off }
        return MainMenu.submenu(menu)
    }

    /// Submenu rebuilt from `tracks` each time it opens.
    private func trackMenu(_ title: String, kind: MPVTrack.Kind, property: String) -> NSMenuItem {
        let menu = NSMenu(title: title)
        watch(menu) { [weak self] menu in
            guard let self else { return }
            menu.removeAllItems()
            for choice in TrackChoice.choices(from: context.player.tracks, kind: kind) {
                let item = ClosureMenuItem(title: choice.title) { [context] in
                    context.perform { try context.player.setProperty(property, choice.propertyValue) }
                }
                item.state = choice.isSelected ? .on : .off
                menu.addItem(item)
            }
        }
        return MainMenu.submenu(menu)
    }

    @available(macOS 15, *)
    private func translateMenu(_ translator: SubtitleTranslator) -> NSMenuItem {
        let menu = NSMenu(title: "Translate")
        watch(menu) { menu in
            menu.removeAllItems()
            let off = ClosureMenuItem(title: "Off") { translator.translate(to: nil) }
            off.state = translator.target == nil ? .on : .off
            menu.addItem(off)
            menu.addItem(.separator())
            for language in translator.languages {
                let item = ClosureMenuItem(title: SubtitleTranslator.name(of: language)) { translator.translate(to: language) }
                item.state = translator.target?.minimalIdentifier == language.minimalIdentifier ? .on : .off
                menu.addItem(item)
            }
        }
        return MainMenu.submenu(menu)
    }

    @discardableResult
    private func add(_ menu: NSMenu, _ title: String, _ key: String, _ modifiers: NSEvent.ModifierFlags = [],
                     _ action: @escaping @MainActor () -> Void) -> NSMenuItem {
        let item = ClosureMenuItem(title: title, keyEquivalent: key, handler: action)
        item.keyEquivalentModifierMask = modifiers
        menu.addItem(item)
        return item
    }

    private func watch(_ menu: NSMenu, _ update: @escaping @MainActor (NSMenu) -> Void) {
        let updater = MenuUpdater(update)
        menu.delegate = updater
        updaters.append(updater)
    }

    // MARK: Actions

    private func adjust(_ property: String, by step: Double, message: (Double) -> String) {
        context.perform {
            try context.player.command("add", property, String(step))
            if let value = context.player.property(property)?.double { context.showOSD(message(value)) }
        }
    }

    private func adjust(_ property: String, to value: Double, message: (Double) -> String) {
        context.perform {
            try context.player.setProperty(property, value)
            context.showOSD(message(value))
        }
    }

    private func addSubtitleFile() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = PlayerContext.subtitleExtensions.compactMap { UTType(filenameExtension: $0) }
        guard panel.runModal() == .OK else { return }
        context.open(panel.urls)
    }

    private func selectExternalSubtitle() {
        let subs = context.player.tracks.filter { $0.kind == .sub }
        guard prefersExternal, !subs.contains(where: { $0.isSelected && $0.isExternal }),
              let external = subs.first(where: \.isExternal) else { return }
        context.perform { try context.player.setProperty("sid", external.id) }
    }

    private func toggleNightMode() {
        let player = context.player
        context.perform {
            let on = !NightMode.isOn(player)
            try NightMode.set(on, on: player)
            context.showOSD(on ? "Night mode on" : "Night mode off")
        }
    }

    private func toggleSync() {
        if let syncWork {
            syncWork.cancel()
            return
        }
        let player = context.player
        guard let path = player.path, !player.isIdle else { return context.showOSD("Open a video first") }
        guard let subtitle = player.tracks.first(where: { $0.kind == .sub && $0.isSelected }) else {
            return context.showOSD("Choose a subtitle track first")
        }
        guard subtitle.isExternal, let subtitleFile = subtitle.externalFilename else {
            return context.showOSD("Sync works with subtitle files, not embedded subtitles")
        }
        let audio = player.property("current-tracks/audio")
        let media = audio?["external"]?.bool == true ? audio?["external-filename"]?.string ?? path : path
        let stream = audio?["ff-index"]?.int.map(Int.init)

        context.showOSD("Syncing subtitles...", seconds: 600)
        let progress: @Sendable (Double) -> Void = { fraction in
            Task { @MainActor [weak self] in
                guard let self, syncWork != nil else { return }
                context.showOSD("Syncing subtitles \(Int(fraction * 100))%", seconds: 600)
            }
        }
        let work = Task.detached(priority: .utility) {
            try SubtitleSync.sync(media: URL(fileURLWithPath: media), audioStream: stream,
                                  subtitles: URL(fileURLWithPath: subtitleFile), progress: progress)
        }
        syncWork = work
        Task { [weak self] in
            let result = await work.result
            self?.finishSync(result, file: path, subtitleID: subtitle.id)
        }
    }

    private func finishSync(_ result: Result<SyncResult, Error>, file: String, subtitleID: Int) {
        syncWork = nil
        switch result {
        case .success(let sync):
            let player = context.player
            guard player.path == file, player.tracks.contains(where: { $0.kind == .sub && $0.id == subtitleID && $0.isSelected }) else {
                return context.showOSD("Sync finished for a subtitle that is no longer shown")
            }
            context.perform {
                try player.setProperty("sub-delay", sync.offset)
                context.showOSD(String(format: "Subtitles synced: %+.2f s, %d%% match", sync.offset, Int(sync.score * 100)), seconds: 3)
            }
        case .failure(let error) where error is CancellationError:
            context.showOSD("Sync canceled")
        case .failure(let error):
            context.showOSD("\(error)", seconds: 4)
        }
    }
}

/// Refreshes a menu each time it opens, so track lists and check marks stay current.
private final class MenuUpdater: NSObject, NSMenuDelegate {
    private let update: @MainActor (NSMenu) -> Void

    init(_ update: @escaping @MainActor (NSMenu) -> Void) {
        self.update = update
    }

    func menuNeedsUpdate(_ menu: NSMenu) { update(menu) }
}
