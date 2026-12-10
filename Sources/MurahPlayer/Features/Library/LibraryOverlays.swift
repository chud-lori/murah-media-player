import AppKit
import MurahCore
import Observation
import SwiftUI

/// State the library overlays draw; the feature also hides their views so idle ones take no clicks.
@MainActor
@Observable
final class LibraryOverlayModel {
    var entries: [FileRecord] = []
    var skip: SkipRange.Kind?
}

struct ContinueWatchingView: View {
    let model: LibraryOverlayModel
    let open: (URL) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Continue watching").font(.headline)
            ForEach(model.entries, id: \.identity) { record in
                let url = URL(fileURLWithPath: record.identity.path)
                Button {
                    open(url)
                } label: {
                    HStack {
                        Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(Timeline.format(record.position)).monospacedDigit().foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
        }
        .font(.callout)
        .foregroundStyle(.white)
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 10))
    }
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

/// Places the continue-watching panel and skip button by `OverlayLayout`; clicks elsewhere fall through.
final class LibraryOverlayView: NSView {
    private let continuePanel: NSView
    private let skipButton: NSView

    init(continuePanel: NSView, skipButton: NSView) {
        self.continuePanel = continuePanel
        self.skipButton = skipButton
        super.init(frame: .zero)
        [continuePanel, skipButton].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        let layout = OverlayLayout(bounds: bounds)
        continuePanel.frame = layout.continuePanel ?? .zero
        skipButton.frame = layout.skipButton
    }
}
