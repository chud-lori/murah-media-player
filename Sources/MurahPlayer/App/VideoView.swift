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

    func shutdown(player: MPVController) {
        videoLayer.shutdown(player: player)
    }
}
