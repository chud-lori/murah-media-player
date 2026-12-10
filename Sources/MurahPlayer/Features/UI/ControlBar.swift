import AppKit
import MurahCore
import SwiftUI

func speedLabel(_ speed: Double) -> String {
    String(format: "%gx", (speed * 100).rounded() / 100)
}

/// The bottom control bar plus room above it for the seek preview. Removed from the view tree
/// while hidden, so playback causes no SwiftUI work until the mouse moves.
struct ControlsOverlay: View {
    let context: PlayerContext
    let model: ControlsModel
    let modes: WindowModes

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            if model.isVisible && !model.isIdle {
                ControlBar(context: context, model: model, modes: modes)
                    .frame(height: ControlBar.height)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: model.isVisible)
    }
}

struct ControlBar: View {
    static let height = OverlayLayout.controlBarHeight

    let context: PlayerContext
    let model: ControlsModel
    let modes: WindowModes
    @State private var scrubTime: Double?
    @State private var showsRemaining = false

    var body: some View {
        let player = context.player
        VStack(spacing: 6) {
            SeekBar(context: context, model: model, scrubTime: $scrubTime)
            HStack(spacing: 14) {
                button(player.isPaused ? "play.fill" : "pause.fill", player.isPaused ? "Play" : "Pause") {
                    context.perform { try player.togglePause() }
                }
                timeLabel
                Spacer(minLength: 8)
                trackMenu(.sub, property: "sid", symbol: "captions.bubble", help: "Subtitles", allowsOff: true)
                trackMenu(.audio, property: "aid", symbol: "waveform", help: "Audio track", allowsOff: false)
                speedMenu
                volume
                button("pip.enter", "Mini player") { modes.toggleMini() }
                button("arrow.up.left.and.arrow.down.right", "Full screen") { modes.toggleFullScreen() }
            }
            .frame(height: 22)
        }
        .padding(EdgeInsets(top: 14, leading: 16, bottom: 10, trailing: 16))
        .foregroundStyle(.white.opacity(0.92))
        .font(.system(size: 12, weight: .medium))
        .background(LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .top, endPoint: .bottom))
        .onHover { model.isHoveringControls = $0 }
    }

    private var timeLabel: some View {
        let player = context.player
        let shown = scrubTime ?? player.position
        let right = showsRemaining
            ? "-" + Timeline.format(player.duration - shown, duration: player.duration)
            : Timeline.format(player.duration)
        return Text("\(Timeline.format(shown, duration: player.duration)) / \(right)")
            .monospacedDigit()
            .onTapGesture { showsRemaining.toggle() }
            .help("Show remaining time")
    }

    @ViewBuilder
    private func trackMenu(_ kind: MPVTrack.Kind, property: String, symbol: String, help: String, allowsOff: Bool) -> some View {
        let player = context.player
        let tracks = player.tracks.filter { $0.kind == kind }
        if tracks.count > (allowsOff ? 0 : 1) {
            let selection = Binding<Int>(
                get: { tracks.first(where: \.isSelected)?.id ?? 0 },
                set: { id in context.perform { id == 0 ? try player.setProperty(property, "no") : try player.setProperty(property, id) } })
            Menu {
                Picker(help, selection: selection) {
                    if allowsOff { Text("Off").tag(0) }
                    ForEach(tracks) { Text($0.displayName).tag($0.id) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                Image(systemName: symbol)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(help)
        }
    }

    private var speedMenu: some View {
        let player = context.player
        return Menu {
            ForEach([0.5, 0.75, 1, 1.25, 1.5, 2], id: \.self) { speed in
                Button(speedLabel(speed)) { context.perform { try player.setProperty("speed", speed) } }
            }
        } label: {
            Text(speedLabel(player.speed)).monospacedDigit()
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Speed")
    }

    private var volume: some View {
        let player = context.player
        let silent = player.isMuted || player.volume == 0
        return HStack(spacing: 6) {
            button(silent ? "speaker.slash.fill" : "speaker.wave.2.fill", silent ? "Unmute" : "Mute") {
                context.perform { try player.setProperty("mute", !player.isMuted) }
            }
            Slider(value: Binding(get: { player.volume }, set: { v in context.perform { try player.setProperty("volume", v) } }), in: 0...100)
                .controlSize(.mini)
                .tint(.white)
                .frame(width: 72)
                .focusable(false)
                .accessibilityLabel("Volume")
        }
    }

    private func button(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// Timeline with markers, hover time and thumbnail. Drag seeks to keyframes live and lands exactly.
struct SeekBar: View {
    let context: PlayerContext
    let model: ControlsModel
    @Binding var scrubTime: Double?
    @State private var hoverX: Double?

    private static let previewWidth: Double = 160

    var body: some View {
        let player = context.player
        GeometryReader { geometry in
            let width = geometry.size.width
            let duration = player.duration
            let x = { (time: Double) in Timeline.x(forTime: time, width: width, duration: duration) }
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.22))
                Capsule().fill(.white).frame(width: x(scrubTime ?? player.position))
                ForEach(context.markers) { marker in
                    if let end = marker.end {
                        Rectangle().fill(Self.color(marker.kind).opacity(0.6))
                            .frame(width: max(2, x(end) - x(marker.start)))
                            .offset(x: x(marker.start))
                    } else {
                        RoundedRectangle(cornerRadius: 1).fill(Self.color(marker.kind))
                            .frame(width: 2, height: 10)
                            .offset(x: x(marker.start) - 1)
                    }
                }
            }
            .frame(height: hoverX == nil ? 4 : 6)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let point):
                    hoverX = point.x
                    model.thumbnails?.request(Timeline.time(atX: point.x, width: width, duration: duration))
                case .ended:
                    hoverX = nil
                }
            }
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { drag in
                    guard duration > 0 else { return }
                    let time = Timeline.time(atX: drag.location.x, width: width, duration: duration)
                    scrubTime = time
                    hoverX = drag.location.x
                    model.thumbnails?.request(time)
                    context.perform { try player.command("seek", String(time), "absolute+keyframes") }
                }
                .onEnded { drag in
                    guard duration > 0 else { return }
                    let time = Timeline.time(atX: drag.location.x, width: width, duration: duration)
                    context.perform { try player.seek(to: time) }
                    scrubTime = nil
                })
            .overlay(alignment: .bottomLeading) {
                if let hoverX, duration > 0 {
                    preview(atX: hoverX, width: width, duration: duration)
                }
            }
        }
        .frame(height: 16)
        .animation(.easeOut(duration: 0.12), value: hoverX == nil)
        .accessibilityLabel("Position")
    }

    private func preview(atX hoverX: Double, width: Double, duration: Double) -> some View {
        let time = Timeline.time(atX: hoverX, width: width, duration: duration)
        let tolerance = Timeline.time(atX: 6, width: width, duration: duration)
        let marker = context.markers.first { abs($0.start - time) <= tolerance }
        let center = min(max(hoverX, Self.previewWidth / 2), width - Self.previewWidth / 2)
        return VStack(spacing: 4) {
            if let image = model.thumbnails?.current?.image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(.white.opacity(0.25), lineWidth: 1))
            } else if let failure = model.thumbnails?.failure {
                Text(failure).foregroundStyle(.white.opacity(0.6))
            }
            if let marker { Text(marker.label).lineLimit(1) }
            Text(Timeline.format(time, duration: duration))
                .monospacedDigit()
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(.black.opacity(0.7), in: Capsule())
        }
        .frame(width: Self.previewWidth)
        .offset(x: center - Self.previewWidth / 2, y: -22)
        .allowsHitTesting(false)
    }

    private static func color(_ kind: SeekMarker.Kind) -> Color {
        switch kind {
        case .bookmark: Color(red: 1, green: 0.8, blue: 0.3)
        case .chapter: .white.opacity(0.7)
        case .intro, .credits: Color(red: 0.45, green: 0.7, blue: 1)
        }
    }
}

struct OSDView: View {
    let context: PlayerContext

    var body: some View {
        VStack {
            if let message = context.osdMessage {
                Text(message)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
                    .transition(.opacity)
            }
        }
        .padding(.leading, 16)
        .padding(.top, 36)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .animation(.easeOut(duration: 0.15), value: context.osdMessage)
    }
}

struct IdlePrompt: View {
    let model: ControlsModel

    var body: some View {
        if model.isIdle {
            VStack(spacing: 12) {
                Image(systemName: "play.rectangle")
                    .font(.system(size: 40, weight: .light))
                    .foregroundStyle(.white.opacity(0.35))
                Text("Drop a video here")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.white.opacity(0.8))
                Button("Open...") {
                    NSApp.sendAction(#selector(AppDelegate.openDocument(_:)), to: nil, from: nil)
                }
                .controlSize(.large)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
