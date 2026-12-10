import AppKit
import MurahCore
import Observation
import SwiftUI

/// State the library overlays draw; the feature also hides their views so idle ones take no clicks.
@MainActor
@Observable
final class LibraryOverlayModel {
    var skip: SkipRange.Kind?
}

struct SkipButton: View {
    let model: LibraryOverlayModel
    let action: () -> Void

    var body: some View {
        Button(model.skip == .credits ? "Skip credits" : "Skip intro", action: action)
            .buttonStyle(.plain)
            .font(.callout.weight(.semibold))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 8))
    }
}

/// Places the skip button by `OverlayLayout`; clicks elsewhere fall through.
final class LibraryOverlayView: NSView {
    private let skipButton: NSView

    init(skipButton: NSView) {
        self.skipButton = skipButton
        super.init(frame: .zero)
        addSubview(skipButton)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        skipButton.frame = OverlayLayout(bounds: bounds).skipButton
    }
}
