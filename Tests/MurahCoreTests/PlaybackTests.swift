import CoreGraphics
import Testing
@testable import MurahCore

@Test(arguments: [
    CGSize(width: 960, height: 540),
    CGSize(width: 1920, height: 1080),
    CGSize(width: 640, height: 360),
    CGSize(width: 400, height: 225),
    CGSize(width: 320, height: 180),
])
func skipButtonStaysInsideAndAboveTheControlBar(size: CGSize) {
    let bounds = CGRect(origin: .zero, size: size)
    let layout = OverlayLayout(bounds: bounds)
    let controlBar = CGRect(x: 0, y: 0, width: size.width, height: OverlayLayout.controlBarHeight)

    #expect(bounds.contains(layout.skipButton))
    #expect(!layout.skipButton.intersects(controlBar))
}
