import AppKit
import MurahCore

/// Window sizing from the video, full screen, float on top and the floating mini player.
@MainActor
final class WindowModes {
    private let context: PlayerContext
    private var videoSize: NSSize?
    private var miniRestore: (frame: NSRect, behavior: NSWindow.CollectionBehavior)?
    private var entersMiniAfterFullScreen = false
    private(set) var isFloating = false
    var onChange: @MainActor () -> Void = {}

    var isMini: Bool { miniRestore != nil }
    private var window: NSWindow? { context.window }
    private var isFullScreen: Bool { window?.styleMask.contains(.fullScreen) == true }

    init(context: PlayerContext) {
        self.context = context
    }

    func attach(_ window: NSWindow) {
        NotificationCenter.default.addObserver(forName: NSWindow.didExitFullScreenNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.entersMiniAfterFullScreen else { return }
                self.entersMiniAfterFullScreen = false
                self.toggleMini()
            }
        }
    }

    /// `dw`/`dh` already include the pixel aspect, so anamorphic video gets the right shape.
    func videoParamsChanged(_ params: MPVNode) {
        guard let width = params["dw"]?.double, let height = params["dh"]?.double, width > 0, height > 0 else { return }
        let size = NSSize(width: width, height: height)
        guard size != videoSize else { return }
        videoSize = size
        window?.contentAspectRatio = size
        if isMini {
            placeMini()
        } else {
            resize(scale: 1)
        }
    }

    func resize(scale: CGFloat) {
        guard let window, let videoSize, !isFullScreen, let screen = window.screen ?? NSScreen.main else { return }
        let content = Self.fit(NSSize(width: videoSize.width * scale, height: videoSize.height * scale), in: screen.visibleFrame.size)
        var frame = window.frameRect(forContentRect: NSRect(origin: .zero, size: content))
        frame.origin = NSPoint(x: window.frame.midX - frame.width / 2, y: window.frame.midY - frame.height / 2)
        window.setFrame(window.constrainFrameRect(frame, to: screen), display: true, animate: true)
    }

    func toggleFullScreen() {
        if isMini { toggleMini() }
        window?.toggleFullScreen(nil)
    }

    func toggleFloatOnTop() {
        isFloating.toggle()
        applyLevel()
        onChange()
    }

    /// Picture in Picture stand-in: a small floating window in the screen corner on every space.
    func toggleMini() {
        guard let window else { return }
        if let restore = miniRestore {
            miniRestore = nil
            window.collectionBehavior = restore.behavior
            applyLevel()
            window.setFrame(restore.frame, display: true, animate: true)
        } else if isFullScreen {
            entersMiniAfterFullScreen = true
            window.toggleFullScreen(nil)
            return
        } else {
            miniRestore = (window.frame, window.collectionBehavior)
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            applyLevel()
            placeMini()
        }
        onChange()
    }

    private func placeMini() {
        guard let window, let screen = window.screen ?? NSScreen.main else { return }
        let aspect = videoSize.map { $0.height / $0.width } ?? 9 / 16
        let content = NSSize(width: 400, height: (400 * aspect).rounded())
        var frame = window.frameRect(forContentRect: NSRect(origin: .zero, size: content))
        let visible = screen.visibleFrame
        frame.origin = NSPoint(x: visible.maxX - frame.width - 20, y: visible.minY + 20)
        window.setFrame(frame, display: true, animate: true)
    }

    private func applyLevel() {
        window?.level = isFloating || isMini ? .floating : .normal
    }

    /// Scales `size` down to 90% of the screen and up to the minimum window width.
    private static func fit(_ size: NSSize, in bounds: NSSize) -> NSSize {
        let shrink = min(1, bounds.width * 0.9 / size.width, bounds.height * 0.9 / size.height)
        let factor = shrink * max(1, 320 / (size.width * shrink))
        return NSSize(width: (size.width * factor).rounded(), height: (size.height * factor).rounded())
    }
}
