import IOKit.pwr_mgt
import MediaPlayer
import MurahCore

/// Media keys, the Now Playing widget, and keeping the Mac awake while playing.
@MainActor
final class SystemMedia {
    private let context: PlayerContext
    private var sleepAssertion: IOPMAssertionID?

    init(context: PlayerContext) {
        self.context = context
        let player = context.player
        // core-idle is true when paused, stopped or waiting for data.
        player.observe("core-idle") { [weak self] in self?.preventSleep(!($0.bool ?? true)) }
        for name in ["pause", "speed", "idle-active"] {
            player.observe(name) { [weak self] _ in self?.updateNowPlaying() }
        }
        player.onEvent { [weak self] event in
            if event == .fileLoaded || event == .playbackRestart { self?.updateNowPlaying() }
        }
        registerCommands()
    }

    private func preventSleep(_ prevent: Bool) {
        if prevent, sleepAssertion == nil {
            // Audio, or audio with cover art, keeps the Mac awake but lets the display sleep.
            let video = context.player.property("current-tracks/video")
            let showsVideo = video != nil && video?["albumart"]?.bool != true
            let type = showsVideo ? kIOPMAssertionTypePreventUserIdleDisplaySleep : kIOPMAssertionTypePreventUserIdleSystemSleep
            var id = IOPMAssertionID(0)
            let result = IOPMAssertionCreateWithName(
                type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), "Playing media" as CFString, &id)
            guard result == kIOReturnSuccess else { return context.showOSD("Could not keep the Mac awake") }
            sleepAssertion = id
        } else if !prevent, let id = sleepAssertion {
            IOPMAssertionRelease(id)
            sleepAssertion = nil
        }
    }

    /// Elapsed time and rate are enough; the system extrapolates the position between updates.
    /// The controller's published state is current here; only time-pos is read live, since it is coalesced.
    private func updateNowPlaying() {
        let player = context.player
        let center = MPNowPlayingInfoCenter.default()
        guard !player.isIdle else {
            center.nowPlayingInfo = nil
            center.playbackState = .stopped
            return
        }
        let paused = player.isPaused
        center.nowPlayingInfo = [
            MPMediaItemPropertyTitle: player.mediaTitle ?? "",
            MPMediaItemPropertyPlaybackDuration: player.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: player.property("time-pos")?.double ?? player.position,
            MPNowPlayingInfoPropertyPlaybackRate: paused ? 0 : player.speed,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue,
        ]
        center.playbackState = paused ? .paused : .playing
    }

    private func registerCommands() {
        let center = MPRemoteCommandCenter.shared()
        let context = context
        let player = context.player
        center.playCommand.addTarget(handler: Self.handler { _ in context.perform { try player.setProperty("pause", false) } })
        center.pauseCommand.addTarget(handler: Self.handler { _ in context.perform { try player.setProperty("pause", true) } })
        center.togglePlayPauseCommand.addTarget(handler: Self.handler { _ in context.perform { try player.togglePause() } })
        center.nextTrackCommand.addTarget(handler: Self.handler { _ in context.perform { try player.command("playlist-next") } })
        center.previousTrackCommand.addTarget(handler: Self.handler { _ in context.perform { try player.command("playlist-prev") } })
        center.changePlaybackPositionCommand.addTarget(handler: Self.handler { position in
            if let position { context.perform { try player.seek(to: position) } }
        })
    }

    /// Built outside the main actor because the system may call remote command handlers on any thread.
    private nonisolated static func handler(
        _ action: @escaping @MainActor @Sendable (Double?) -> Void
    ) -> (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        { event in
            let position = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime
            Task { @MainActor in action(position) }
            return .success
        }
    }
}
