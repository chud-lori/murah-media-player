import AppKit

/// Package B entry point: subtitle and audio tracks, delay, styling, auto-sync, night mode.
@MainActor
final class SubtitlesFeature: PlayerFeature {
    private let context: PlayerContext

    init(context: PlayerContext) {
        self.context = context
    }
}
