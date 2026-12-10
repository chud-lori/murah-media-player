import AppKit
import MurahCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var context: PlayerContext!
    private var windowController: PlayerWindowController!
    private var features: [any PlayerFeature] = []
    private var pendingURLs: [URL] = []

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.appearance = NSAppearance(named: .darkAqua)
        let player: MPVController
        do {
            player = try MPVController()
        } catch {
            fatalError("mpv failed to start: \(error)")
        }
        context = PlayerContext(player: player)

        let ui = UIFeature(context: context)
        let subtitles = SubtitlesFeature(context: context)
        let library = LibraryFeature(context: context)
        let home = HomeFeature(context: context)
        home.feed = library.homeFeed
        features = [ui, subtitles, library, home]

        do {
            windowController = try PlayerWindowController(context: context, overlays: home.overlays + library.overlays + subtitles.overlays + ui.overlays)
        } catch {
            fatalError("Video output failed to start: \(error)")
        }
        context.window = windowController.window
        NSApp.mainMenu = MainMenu.build(featureMenus: features.flatMap(\.menus), target: self)
        NSApp.mainMenu?.item(withTitle: "File")?.submenu?.insertItem(library.openRecentItem, at: 1)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        windowController.showWindow(nil)
        if !pendingURLs.isEmpty {
            context.open(pendingURLs)
            pendingURLs = []
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        // Only local files: a URL handed over by another app must not make the player fetch from the network.
        let urls = urls.filter(\.isFileURL)
        guard !urls.isEmpty else { return }
        guard context != nil, windowController?.window?.isVisible == true else {
            pendingURLs += urls
            return
        }
        context.open(urls)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        windowController.shutdown()
    }

    @objc func openDocument(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = MediaTypes.openable
        guard panel.runModal() == .OK else { return }
        context.open(panel.urls)
    }
}
