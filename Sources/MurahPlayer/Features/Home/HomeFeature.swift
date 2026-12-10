import AppKit
import MurahCore
import Observation
import SwiftUI

/// What the home screen draws. Changes only when the feed does, never on playback ticks.
@MainActor
@Observable
final class HomeModel {
    var content: HomeContent = .empty
    /// Bumped on every feed change: a regenerated thumbnail keeps its URL, so cards reload it from disk.
    var revision = 0
}

/// The screen shown while nothing plays: first-launch drop zone, or continue-watching cards and recent files.
@MainActor
final class HomeFeature: PlayerFeature {
    private let context: PlayerContext
    private let model = HomeModel()
    private let view: NSHostingView<HomeView>
    private var isIdle = true

    /// The library's lists; without them the home screen shows its empty state.
    var feed: (any HomeFeedProviding)? {
        didSet {
            feed?.onChange = { [weak self] in self?.update() }
            update()
        }
    }

    init(context: PlayerContext) {
        self.context = context
        view = NSHostingView(rootView: HomeView(model: model) { [weak context] urls in context?.open(urls) })
        // The home screen fills whatever the window is; it must never set the window's size.
        view.sizingOptions = []
        context.player.observe("idle-active") { [weak self] in self?.idleChanged($0.bool ?? true) }
    }

    var overlays: [NSView] { [view] }

    private func idleChanged(_ idle: Bool) {
        isIdle = idle
        view.isHidden = !idle
        if idle { update() }
        guard let window = view.window else { return }
        if idle {
            // Tab then moves straight into the cards.
            window.makeFirstResponder(view)
        } else if let responder = window.firstResponder as? NSView, responder.isDescendant(of: view) {
            window.makeFirstResponder(nil)
        }
    }

    /// Hidden while playing, so feed changes then wait until the screen shows again.
    private func update() {
        guard isIdle else { return }
        model.content = HomeContent(continueWatching: feed?.continueWatching ?? [], recent: feed?.recent ?? [])
        model.revision += 1
    }
}
