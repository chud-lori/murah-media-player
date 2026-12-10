import AppKit
import MurahCore
import SwiftUI

/// Package A entry point: controls, OSD, playback menu. Minimal foundation version.
@MainActor
final class UIFeature: PlayerFeature {
    private let context: PlayerContext

    init(context: PlayerContext) {
        self.context = context
    }

    var overlays: [NSView] {
        let bar = NSHostingView(rootView: ControlBar(context: context))
        bar.frame = NSRect(x: 0, y: 0, width: 960, height: 56)
        bar.autoresizingMask = [.width, .maxYMargin]
        return [bar]
    }

    var menus: [NSMenuItem] {
        let menu = NSMenu(title: "Playback")
        add(menu, "Play/Pause", " ", []) { try $0.togglePause() }
        add(menu, "Forward 5 Seconds", String(UnicodeScalar(NSRightArrowFunctionKey)!), []) { try $0.seek(by: 5) }
        add(menu, "Back 5 Seconds", String(UnicodeScalar(NSLeftArrowFunctionKey)!), []) { try $0.seek(by: -5) }
        return [MainMenu.submenu(menu)]
    }

    private func add(_ menu: NSMenu, _ title: String, _ key: String, _ modifiers: NSEvent.ModifierFlags,
                     _ action: @escaping @MainActor (MPVController) throws -> Void) {
        let item = ClosureMenuItem(title: title, keyEquivalent: key) { [context] in
            context.perform { try action(context.player) }
        }
        item.keyEquivalentModifierMask = modifiers
        menu.addItem(item)
    }
}

struct ControlBar: View {
    let context: PlayerContext
    @State private var scrubPosition: Double?

    var body: some View {
        let player = context.player
        HStack(spacing: 12) {
            Button {
                context.perform { try player.togglePause() }
            } label: {
                Image(systemName: player.isPaused ? "play.fill" : "pause.fill")
                    .frame(width: 20)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(player.isPaused ? "Play" : "Pause")

            Text(timeString(scrubPosition ?? player.position)).monospacedDigit()
            Slider(
                value: Binding(get: { scrubPosition ?? player.position }, set: { scrubPosition = $0 }),
                in: 0...max(player.duration, 1)
            ) { editing in
                if !editing, let target = scrubPosition {
                    context.perform { try player.seek(to: target) }
                    scrubPosition = nil
                }
            }
            .disabled(player.isIdle)
            Text(timeString(player.duration)).monospacedDigit()
        }
        .font(.callout)
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black.opacity(0.55))
        .overlay(alignment: .topLeading) {
            if let message = context.osdMessage {
                Text(message).padding(6).offset(y: -36)
            }
        }
    }

    private func timeString(_ seconds: Double) -> String {
        let s = Int(seconds.isFinite ? max(seconds, 0) : 0)
        return s >= 3600
            ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
            : String(format: "%d:%02d", s / 60, s % 60)
    }
}
