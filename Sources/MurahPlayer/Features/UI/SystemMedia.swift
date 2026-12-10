import IOKit.pwr_mgt
import MediaPlayer
import MurahCore

/// Media keys, the Now Playing widget, and keeping the display awake while playing.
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
            var id = IOPMAssertionID(0)
            let result = IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn), "Playing video" as CFString, &id)
            guard result == kIOReturnSuccess else { return context.showOSD("Could not keep the display awake") }
            sleepAssertion = id
        } else if !prevent, let id = sleepAssertion {
            IOPMAssertionRelease(id)
            sleepAssertion = nil
        }
    }

    /// Elapsed time and rate are enough; the system extrapolates the position between updates.
    private func updateNowPlaying() {
        let player = context.player
        let center = MPNowPlayingInfoCenter.default()
        guard player.property("idle-active")?.bool == false else {
            center.nowPlayingInfo = nil
            center.playbackState = .stopped
            return
        }
        let paused = player.property("pause")?.bool ?? false
        center.nowPlayingInfo = [
            MPMediaItemPropertyTitle: player.property("media-title")?.string ?? "",
            MPMediaItemPropertyPlaybackDuration: player.property("duration")?.double ?? 0,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: player.property("time-pos")?.double ?? 0,
            MPNowPlayingInfoPropertyPlaybackRate: paused ? 0 : player.property("speed")?.double ?? 1,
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
