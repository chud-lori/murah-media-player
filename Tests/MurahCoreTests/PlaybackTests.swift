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
func overlaysDoNotOverlapOrCoverTheControlBar(size: CGSize) {
    let bounds = CGRect(origin: .zero, size: size)
    let layout = OverlayLayout(bounds: bounds)
    let controlBar = CGRect(x: 0, y: 0, width: size.width, height: OverlayLayout.controlBarHeight)

    #expect(bounds.contains(layout.idlePrompt))
    #expect(bounds.contains(layout.skipButton))
    #expect(!layout.skipButton.intersects(controlBar))
    if let panel = layout.continuePanel {
        #expect(bounds.contains(panel))
        #expect(!panel.intersects(layout.idlePrompt))
        #expect(panel.height >= OverlayLayout.minimumContinueHeight)
    }
}

@Test func placesContinueWatchingBelowTheIdlePromptInTheDefaultWindow() throws {
    let layout = OverlayLayout(bounds: CGRect(x: 0, y: 0, width: 960, height: 540))
    let panel = try #require(layout.continuePanel)
    #expect(panel.size == OverlayLayout.continueSize)
    #expect(panel.midX == 480)
    #expect(layout.idlePrompt.size == OverlayLayout.idleSize)
    #expect(layout.idlePrompt.minY >= panel.maxY + OverlayLayout.gap)
    #expect(layout.idlePrompt.maxY <= 540 - OverlayLayout.titleBarHeight)
}

@Test func dropsContinueWatchingWhenTheWindowIsTooShort() {
    let layout = OverlayLayout(bounds: CGRect(x: 0, y: 0, width: 400, height: 225))
    #expect(layout.continuePanel == nil)
    #expect(layout.idlePrompt.midY == 112.5)
}
