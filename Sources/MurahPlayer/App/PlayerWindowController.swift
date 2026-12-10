import AppKit
import MurahCore

@MainActor
final class PlayerWindowController: NSWindowController, NSWindowDelegate {
    private let context: PlayerContext
    private let videoView: VideoView

    init(context: PlayerContext, overlays: [NSView]) throws {
        self.context = context
        videoView = try VideoView(player: context.player)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 960, height: 540),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.backgroundColor = .black
        window.minSize = NSSize(width: 320, height: 180)
        window.collectionBehavior = [.fullScreenPrimary]
        window.setFrameAutosaveName("PlayerWindow")
        window.center()

        let content = DropTargetView(frame: window.contentLayoutRect)
        content.onDrop = { [weak context] urls in context?.open(urls) }
        videoView.frame = content.bounds
        videoView.autoresizingMask = [.width, .height]
        content.addSubview(videoView)
        for overlay in overlays {
            if overlay.frame == .zero {
                overlay.frame = content.bounds
                overlay.autoresizingMask = [.width, .height]
            }
            content.addSubview(overlay)
        }
        window.contentView = content
        super.init(window: window)
        window.delegate = self
        context.player.observe("media-title") { [weak window] in window?.title = $0.string ?? "Murah Player" }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func shutdown() {
        videoView.shutdown(player: context.player)
    }
}

/// Accepts dropped media files and hands them to `onDrop`.
final class DropTargetView: NSView {
    var onDrop: (([URL]) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        fileURLs(sender).isEmpty ? [] : .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = fileURLs(sender)
        guard !urls.isEmpty else { return false }
        onDrop?(urls)
        return true
    }

    /// Local media and subtitle files; anything else dropped on the window is ignored.
    static func accepts(_ url: URL) -> Bool {
        url.isFileURL && (MediaTypes.isPlayable(url) || PlayerContext.subtitleExtensions.contains(url.pathExtension.lowercased()))
    }

    private func fileURLs(_ info: NSDraggingInfo) -> [URL] {
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        return (urls ?? []).filter(Self.accepts)
    }
}
