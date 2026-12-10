import AppKit
import MurahCore
import SwiftUI

/// Resume, history, playlist and next episode, bookmarks, per-show memory.
@MainActor
final class LibraryFeature: NSObject, PlayerFeature, NSMenuDelegate {
    private let context: PlayerContext
    private let library: Library?
    /// Lists for the home screen; nil when the library could not be opened.
    let homeFeed: HomeFeed?
    private let model = LibraryOverlayModel()

    /// The file mpv is playing, with what was last sampled from it.
    private struct Playing {
        let url: URL
        let identity: FileIdentity
        var position: Double = 0
        var duration: Double = 0
        var subtitleLanguage: String?
        var audioLanguage: String?
        var subtitleDelay: Double = 0
        var ranges: [SkipRange] = []
        var autoSkipped: Set<Double> = []
    }

    private var playing: Playing?
    private var introStart: Double?
    private var ticks = 0
    private var timer: Timer?
    private var isPaused = true
    private var isIdle = true
    private var updaters: [MenuUpdater] = []
    /// Hashing reads 128 KB, so each file is identified once until it changes on disk.
    private var identities: [String: (modified: Date?, identity: FileIdentity)] = [:]
    /// Files whose resume position went in as a load option; others are resumed when they load.
    private var startApplied: Set<String> = []

    private lazy var continueView: NSView = {
        let view = NSHostingView(rootView: ContinueWatchingView(model: model) { [weak self] url in self?.context.open([url]) })
        view.isHidden = true
        return view
    }()

    private lazy var skipView: NSView = {
        let view = NSHostingView(rootView: SkipButton(model: model) { [weak self] in self?.skipCurrent() })
        view.isHidden = true
        return view
    }()

    private let libraryMenu = NSMenu(title: "Library")
    private let continueMenu = NSMenu(title: "Continue Watching")
    private let goToMenu = NSMenu(title: "Bookmarks")
    private let renameMenu = NSMenu(title: "Rename Bookmark")
    private let deleteMenu = NSMenu(title: "Delete Bookmark")
    private let recentMenu = NSMenu(title: "Open Recent")
    private var skipItem: NSMenuItem!
    private var autoSkipItem: NSMenuItem!

    init(context: PlayerContext) {
        self.context = context
        do {
            let library = try Library(store: LibraryStore.standard())
            self.library = library
            homeFeed = HomeFeed(library: library)
            if let aside = library.setAside {
                context.showOSD("Library file could not be read, kept a copy as \(aside.lastPathComponent)", seconds: 6)
            }
        } catch {
            library = nil
            homeFeed = nil
            context.showOSD("Library unavailable: \(error)", seconds: 6)
        }
        super.init()
        guard library != nil else { return }

        context.loadOptionProviders.append { [weak self] url in self?.loadOptions(for: url) ?? [:] }
        let player = context.player
        player.observe("path") { [weak self] in self?.pathChanged($0.string) }
        player.observe("idle-active") { [weak self] in self?.idleChanged($0.bool ?? true) }
        player.observe("pause") { [weak self] in self?.pauseChanged($0.bool ?? false) }
        player.observe("eof-reached") { [weak self] in if $0.bool == true { self?.reachedEnd() } }
        player.observe("chapter-list") { [weak self] _ in self?.refreshRanges() }
        player.observe("sub-delay") { [weak self] in self?.playing?.subtitleDelay = $0.double ?? 0 }
        player.onEvent { [weak self] event in
            if event == .playbackRestart { self?.tick() }
            if event == .fileLoaded { self?.fileLoaded() }
        }
        _ = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.flush() }
        }
    }

    private lazy var overlayView = LibraryOverlayView(continuePanel: continueView, skipButton: skipView)

    var overlays: [NSView] { [overlayView] }

    lazy var menus: [NSMenuItem] = {
        let menu = libraryMenu
        menu.delegate = self
        menu.addItem(submenuItem(continueMenu))
        menu.addItem(ClosureMenuItem(title: "Next Episode", keyEquivalent: "n") { [weak self] in self?.playNextEpisode(announceMissing: true) })
        menu.items.last?.keyEquivalentModifierMask = [.command, .shift]
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: "Add Bookmark", keyEquivalent: "b") { [weak self] in self?.addBookmark() })
        menu.addItem(ClosureMenuItem(title: "Next Bookmark", keyEquivalent: arrow(NSRightArrowFunctionKey)) { [weak self] in self?.jumpBookmark(forward: true) })
        menu.items.last?.keyEquivalentModifierMask = [.command, .option]
        menu.addItem(ClosureMenuItem(title: "Previous Bookmark", keyEquivalent: arrow(NSLeftArrowFunctionKey)) { [weak self] in self?.jumpBookmark(forward: false) })
        menu.items.last?.keyEquivalentModifierMask = [.command, .option]
        for submenu in [goToMenu, renameMenu, deleteMenu] { menu.addItem(submenuItem(submenu)) }
        menu.addItem(.separator())
        skipItem = ClosureMenuItem(title: "Skip Intro", keyEquivalent: "k") { [weak self] in self?.skipCurrent() }
        menu.addItem(skipItem)
        menu.addItem(ClosureMenuItem(title: "Mark Intro Start") { [weak self] in self?.markIntroStart() })
        menu.addItem(ClosureMenuItem(title: "Mark Intro End") { [weak self] in self?.markIntroEnd() })
        menu.addItem(ClosureMenuItem(title: "Clear Marked Intro") { [weak self] in self?.updateShow { $0.intro = nil } })
        autoSkipItem = ClosureMenuItem(title: "Skip Intro and Credits Automatically") { [weak self] in
            self?.updateShow { $0.autoSkip.toggle() }
        }
        menu.addItem(autoSkipItem)
        return [MainMenu.submenu(menu)]
    }()

    /// File > Open Recent, inserted into the File menu by the app.
    lazy var openRecentItem: NSMenuItem = submenuItem(recentMenu)

    // MARK: Menus

    private func submenuItem(_ submenu: NSMenu) -> NSMenuItem {
        let updater = ShortcutFreeMenuUpdater { [weak self] in self?.menuNeedsUpdate($0) }
        submenu.delegate = updater
        updaters.append(updater)
        return MainMenu.submenu(submenu)
    }

    private func arrow(_ key: Int) -> String { String(UnicodeScalar(key)!) }

    func menuNeedsUpdate(_ menu: NSMenu) {
        switch menu {
        case libraryMenu:
            let kind = playing.flatMap { p in p.ranges.first { $0.contains(context.player.position) }?.kind }
            skipItem.title = kind == .credits ? "Skip Credits" : "Skip Intro"
            autoSkipItem.state = playing.flatMap { library?.show(for: $0.identity).autoSkip } == true ? .on : .off
        case continueMenu:
            let entries = library?.continueWatching() ?? []
            menu.items = entries.map { record in
                let url = URL(fileURLWithPath: record.identity.path)
                return ClosureMenuItem(title: "\(url.lastPathComponent)  \(Timeline.format(record.position))") { [weak self] in
                    self?.context.open([url])
                }
            }
            if entries.isEmpty { menu.addItem(disabledItem("Nothing to Continue")) }
        case recentMenu:
            let entries = library?.recentlyPlayed() ?? []
            let urls = entries.map { URL(fileURLWithPath: $0.identity.path) }
            menu.items = zip(urls, RecentMenu.titles(for: urls)).map { url, title in
                ClosureMenuItem(title: title) { [weak self] in self?.context.open([url]) }
            }
            if !entries.isEmpty { menu.addItem(.separator()) }
            menu.addItem(entries.isEmpty ? disabledItem("Clear Menu") : ClosureMenuItem(title: "Clear Menu") { [weak self] in self?.clearRecent() })
        case goToMenu, renameMenu, deleteMenu:
            let marks = playing.flatMap { library?.bookmarks(for: $0.identity) } ?? []
            let action: @MainActor (LibraryFeature, Bookmark) -> Void = switch menu {
            case goToMenu: { feature, mark in feature.context.perform { try feature.context.player.seek(to: mark.time) } }
            case renameMenu: { feature, mark in feature.renameBookmark(mark) }
            default: { feature, mark in feature.editBookmarks { $0.deleteBookmark($1, id: mark.id) } }
            }
            menu.items = marks.map { mark in
                ClosureMenuItem(title: "\(Timeline.format(mark.time))  \(mark.name)") { [weak self] in
                    if let self { action(self, mark) }
                }
            }
            if marks.isEmpty { menu.addItem(disabledItem("No Bookmarks")) }
        default:
            break
        }
    }

    private func clearRecent() {
        guard let library else { return }
        library.clearRecent()
        context.perform { try library.save() }
        NSDocumentController.shared.clearRecentDocuments(nil)
        homeFeed?.refresh()
    }

    private func disabledItem(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    // MARK: Playback tracking

    private func loadOptions(for url: URL) -> [String: String] {
        // An unreadable file gets no remembered options; mpv reports the open failure itself.
        guard let library, url.isFileURL, let identity = try? identity(of: url) else { return [:] }
        var options: [String: String] = [:]
        if let start = library.resumeStart(for: identity) {
            options["start"] = String(start)
            startApplied.insert(identity.path)
        }
        let show = library.show(for: identity)
        if let lang = show.subtitleLanguage { options["slang"] = lang }
        if let lang = show.audioLanguage { options["alang"] = lang }
        if let delay = show.subtitleDelay { options["sub-delay"] = String(delay) }
        return options
    }

    private func pathChanged(_ path: String?) {
        flush()
        playing = nil
        introStart = nil
        model.skip = nil
        skipView.isHidden = true
        guard library != nil, let path, FileManager.default.fileExists(atPath: path) else { return publishMarkers() }
        let url = URL(fileURLWithPath: path)
        context.perform {
            playing = Playing(url: url, identity: try identity(of: url),
                              subtitleDelay: context.player.property("sub-delay")?.double ?? 0)
        }
        refreshRanges()
    }

    private func identity(of url: URL) throws -> FileIdentity {
        let path = url.standardizedFileURL.path
        let modified = try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        if let cached = identities[path], cached.modified == modified { return cached.identity }
        let identity = try FileIdentity(of: url)
        identities[path] = (modified, identity)
        return identity
    }

    /// Records the open so Recent lists the file before its first progress save, then resumes it.
    private func fileLoaded() {
        // An unreadable file is reported when its path changes; here it is simply not recorded.
        guard let library, let path = context.player.property("path")?.string, FileManager.default.fileExists(atPath: path),
              let identity = try? identity(of: URL(fileURLWithPath: path)) else { return }
        library.recordOpen(identity)
        context.perform { try library.save() }
        homeFeed?.refresh()
        resumeIfNeeded(identity, in: library)
    }

    /// Files queued after the first get no load options, so they seek to their resume position here.
    private func resumeIfNeeded(_ identity: FileIdentity, in library: Library) {
        guard let start = library.resumeStart(for: identity) else { return }
        if startApplied.remove(identity.path) == nil { context.perform { try context.player.seek(to: start) } }
        context.showOSD("Resumed at \(Timeline.format(start))")
    }

    private func idleChanged(_ idle: Bool) {
        isIdle = idle
        model.entries = idle ? library?.continueWatching() ?? [] : []
        continueView.isHidden = model.entries.isEmpty
        if idle { homeFeed?.refresh() }
        updateTimer()
    }

    private func pauseChanged(_ paused: Bool) {
        isPaused = paused
        if paused { flush() }
        updateTimer()
    }

    /// Samples once a second only while a file plays; seeks while paused arrive as playbackRestart.
    private func updateTimer() {
        let running = !isPaused && !isIdle
        guard running != (timer != nil) else { return }
        timer?.invalidate()
        timer = running ? Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        } : nil
        timer?.tolerance = 0.3
    }

    private func tick() {
        guard var current = playing else { return }
        let player = context.player
        if player.duration > 0 {
            current.position = player.position
            current.duration = player.duration
            current.subtitleLanguage = player.tracks.first { $0.kind == .sub && $0.isSelected }?.lang
            current.audioLanguage = player.tracks.first { $0.kind == .audio && $0.isSelected }?.lang
        }
        playing = current
        updateSkip(at: current.position)
        ticks += 1
        // Pause, file changes and quit also flush, so a 30 s interval loses little.
        if ticks % 30 == 0, !player.isPaused { flush() }
    }

    /// Writes the current file's progress and show choices to disk.
    private func flush() {
        guard let library, let current = playing, current.duration > 0 else { return }
        library.recordProgress(current.identity, position: current.position, duration: current.duration)
        library.updateShow(for: current.identity) { show in
            if let lang = current.subtitleLanguage { show.subtitleLanguage = lang }
            if let lang = current.audioLanguage { show.audioLanguage = lang }
            show.subtitleDelay = current.subtitleDelay == 0 ? nil : current.subtitleDelay
        }
        context.perform { try library.save() }
        // mpv may report idle before the path change that flushes the last file.
        if isIdle { homeFeed?.refresh() }
    }

    private func reachedEnd() {
        tick()
        flush()
        guard let current = playing, EpisodeNumber(fileName: current.url.lastPathComponent) != nil else { return }
        let player = context.player
        guard let index = player.property("playlist-pos")?.int, let count = player.property("playlist-count")?.int,
              index == count - 1 else { return }
        playNextEpisode(announceMissing: false)
    }

    /// False when there is nothing to move on to.
    @discardableResult
    private func playNextEpisode(announceMissing: Bool) -> Bool {
        guard let current = playing else {
            context.showOSD("Nothing is playing")
            return false
        }
        let folder = current.url.deletingLastPathComponent()
        var siblings: [URL] = []
        context.perform {
            siblings = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
                .filter(MediaTypes.isPlayable)
        }
        guard let next = Episodes.next(after: current.url, in: siblings) else {
            if announceMissing { context.showOSD("No next episode in this folder") }
            return false
        }
        context.showOSD("Playing \(next.lastPathComponent)")
        context.open([next])
        return true
    }

    // MARK: Skip intro and credits

    private func refreshRanges() {
        guard var current = playing, let library else { return }
        let player = context.player
        let chapters = player.property("chapter-list").map(Chapter.list(from:)) ?? []
        let duration = player.property("duration")?.double ?? player.duration
        current.ranges = SkipRange.resolve(chapters: chapters, duration: duration, markedIntro: library.show(for: current.identity).intro)
        playing = current
        publishMarkers()
    }

    private func updateSkip(at position: Double) {
        guard var current = playing, let library else { return }
        let active = current.ranges.first { $0.contains(position) }
        model.skip = active?.kind
        skipView.isHidden = active == nil
        // Auto-skip each range once, so seeking back into it lets the viewer watch it.
        guard let active, library.show(for: current.identity).autoSkip, !current.autoSkipped.contains(active.range.start) else { return }
        current.autoSkipped.insert(active.range.start)
        playing = current
        skip(active)
    }

    private func skipCurrent() {
        guard let current = playing, let active = current.ranges.first(where: { $0.contains(context.player.position) }) else {
            return context.showOSD("Nothing to skip here")
        }
        skip(active)
    }

    private func skip(_ range: SkipRange) {
        if range.kind == .credits, range.range.end >= context.player.duration - 1,
           var current = playing, EpisodeNumber(fileName: current.url.lastPathComponent) != nil {
            // Skipping the end credits counts as finishing the episode, so it leaves continue watching.
            current.position = current.duration
            playing = current
            flush()
            if playNextEpisode(announceMissing: false) { return }
        }
        context.showOSD(range.kind == .intro ? "Skipped intro" : "Skipped credits")
        context.perform { try context.player.seek(to: range.range.end) }
    }

    private func markIntroStart() {
        guard playing != nil else { return context.showOSD("Nothing is playing") }
        introStart = context.player.position
        context.showOSD("Intro start marked at \(Timeline.format(context.player.position)). Now mark the end.", seconds: 3)
    }

    private func markIntroEnd() {
        let end = context.player.position
        guard let start = introStart, end > start else { return context.showOSD("Mark the intro start first") }
        introStart = nil
        updateShow { $0.intro = TimeRange(start: start, end: end) }
        context.showOSD("Intro saved for every file in this folder", seconds: 3)
    }

    private func updateShow(_ change: (inout ShowMemory) -> Void) {
        guard let library, let current = playing else { return context.showOSD("Nothing is playing") }
        library.updateShow(for: current.identity, change)
        context.perform { try library.save() }
        refreshRanges()
    }

    // MARK: Bookmarks

    private func addBookmark() {
        guard playing != nil else { return context.showOSD("Nothing is playing") }
        let time = context.player.position
        editBookmarks { $0.addBookmark($1, at: time, name: "Bookmark at \(Timeline.format(time))") }
        context.showOSD("Bookmark added at \(Timeline.format(time))")
    }

    private func jumpBookmark(forward: Bool) {
        guard let library, let current = playing else { return context.showOSD("Nothing is playing") }
        let marks = library.bookmarks(for: current.identity)
        let position = context.player.position
        guard let target = forward ? Library.bookmark(after: position, in: marks) : Library.bookmark(before: position, in: marks) else {
            return context.showOSD(forward ? "No later bookmark" : "No earlier bookmark")
        }
        context.showOSD(target.name)
        context.perform { try context.player.seek(to: target.time) }
    }

    private func renameBookmark(_ mark: Bookmark) {
        let alert = NSAlert()
        alert.messageText = "Rename bookmark"
        let field = NSTextField(string: mark.name)
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let newName = field.stringValue.trimmingCharacters(in: .whitespaces)
        guard !newName.isEmpty, newName != mark.name else { return }
        editBookmarks { $0.renameBookmark($1, id: mark.id, to: newName) }
    }

    private func editBookmarks(_ change: (Library, FileIdentity) -> Void) {
        guard let library, let current = playing else { return context.showOSD("Nothing is playing") }
        change(library, current.identity)
        context.perform { try library.save() }
        publishMarkers()
    }

    /// Replaces only this package's markers; other packages may add their own.
    private func publishMarkers() {
        var mine: [SeekMarker] = []
        if let library, let current = playing {
            mine += library.bookmarks(for: current.identity).map {
                SeekMarker(id: "library.bookmark.\($0.id)", kind: .bookmark, start: $0.time, label: $0.name)
            }
            mine += current.ranges.map {
                SeekMarker(id: "library.\($0.kind).\($0.range.start)", kind: $0.kind == .intro ? .intro : .credits,
                           start: $0.range.start, end: $0.range.end, label: $0.kind == .intro ? "Intro" : "Credits")
            }
        }
        context.markers = context.markers.filter { !$0.id.hasPrefix("library.") } + mine
    }
}
