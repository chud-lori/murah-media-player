import AppKit
import MurahCore

final class VideoView: NSView {
    private let videoLayer: VideoLayer

    init(player: MPVController) throws {
        videoLayer = try VideoLayer(player: player)
        super.init(frame: .zero)
        wantsLayer = true
        layer = videoLayer
        layerContentsRedrawPolicy = .duringViewResize
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Native pixel density keeps text subtitles sharp on Retina displays.
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        videoLayer.contentsScale = window?.backingScaleFactor ?? 2
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) {
            [weak self, weak window] _ in
            MainActor.assumeIsolated {
                guard let window else { return }
                self?.videoLayer.setVisible(window.occlusionState.contains(.visible))
            }
        }
    }

    func shutdown(player: MPVController) {
        videoLayer.shutdown(player: player)
    }
}
