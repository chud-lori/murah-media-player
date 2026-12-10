import AppKit

/// Package C entry point: resume, history, playlist and next episode, bookmarks, per-show memory.
@MainActor
final class LibraryFeature: PlayerFeature {
    private let context: PlayerContext

    init(context: PlayerContext) {
        self.context = context
    }
}
