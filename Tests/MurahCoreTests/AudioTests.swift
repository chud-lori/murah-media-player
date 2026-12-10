import Foundation
import Testing
@testable import MurahCore

/// Audio with voiced, syllable-modulated bursts at known times, encoded as 48 kHz stereo AC3.
private struct SpeechFixture {
    let dir: URL
    let audio: URL
    let bursts: [SubtitleCue]

    init(seconds: Double = 120, seed: UInt64 = 42) throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("murah-sync-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        audio = dir.appendingPathComponent("speech.mka")
        bursts = speechBursts(seconds: seconds, seed: seed)
        let gate = bursts.map { String(format: "between(t,%.3f,%.3f)", $0.start, $0.end) }.joined(separator: "+")
        let voice = "(0.3*sin(2*PI*190*t)+0.15*sin(2*PI*380*t)+0.08*sin(2*PI*760*t))*(0.65+0.35*sin(2*PI*4*t))"
        let channel = "\(voice)*(\(gate))+0.002*(2*random(0)-1)"
        try Self.encode("aevalsrc='\(channel)|\(channel)':s=48000:d=\(seconds)", to: audio)
    }

    static func encode(_ source: String, to url: URL) throws {
        try Fixtures.run(Fixtures.ffmpeg(), [
            "-hide_banner", "-loglevel", "error", "-y", "-f", "lavfi", "-i", source,
            "-c:a", "ac3", "-ar", "48000", "-ac", "2", url.path,
        ])
    }

    /// Writes the bursts as an SRT whose times are `offset` seconds early, dropping cues before zero.
    func subtitles(earlyBy offset: Double) throws -> URL {
        let url = dir.appendingPathComponent("speech-\(offset).srt")
        func stamp(_ t: Double) -> String {
            let ms = Int((t * 1000).rounded())
            return String(format: "%02d:%02d:%02d,%03d", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, ms % 1000)
        }
        let cues = bursts.map { ($0.start - offset, $0.end - offset, $0.text) }.filter { $0.0 >= 0 }
        let text = cues.enumerated().map { "\($0.offset + 1)\n\(stamp($0.element.0)) --> \(stamp($0.element.1))\n\($0.element.2)\n" }
        try text.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        return url
    }
}

@Test func decodesTenMillisecondLevelsFromTheFileStart() throws {
    let fixture = try SpeechFixture(seconds: 20)
    defer { try? FileManager.default.removeItem(at: fixture.dir) }
    let levels = try AudioLevels.decode(fixture.audio)
    #expect(abs(levels.count - 2000) <= 5)
    let speech = try #require(VoiceActivity.detect(levels: levels))
    let first = try #require(speech.firstIndex(of: true))
    #expect(abs(Double(first) / 100 - fixture.bursts[0].start) < 0.05)
}

@Test func decodesAudioWhoseChannelLayoutChangesMidStream() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("murah-layout-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    var joined = Data()
    for (name, layout) in [("surround", "5.1"), ("stereo", "stereo")] {
        let part = dir.appendingPathComponent("\(name).ac3")
        try Fixtures.run(Fixtures.ffmpeg(), [
            "-hide_banner", "-loglevel", "error", "-y", "-f", "lavfi", "-i", "sine=frequency=300:sample_rate=48000:duration=1",
            "-af", "aformat=channel_layouts=\(layout)", "-c:a", "ac3", part.path,
        ])
        joined += try Data(contentsOf: part)
    }
    let mixed = dir.appendingPathComponent("mixed.ac3")
    try joined.write(to: mixed)

    let levels = try AudioLevels.decode(mixed)
    #expect(abs(levels.count - 200) <= 5)
    #expect(levels[150] > 0.01)
}

@Test func refusesAudioThatStartsHoursAfterTheFile() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("murah-lead-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appendingPathComponent("late.mka")
    try Fixtures.run(Fixtures.ffmpeg(), [
        "-hide_banner", "-loglevel", "error", "-y",
        "-f", "lavfi", "-i", "sine=duration=1", "-itsoffset", "25200", "-f", "lavfi", "-i", "sine=duration=1",
        "-map", "0", "-map", "1", "-c:a", "ac3", file.path,
    ])
    let error = #expect(throws: AudioDecodeError.self) { try AudioLevels.decode(file, streamIndex: 1) }
    #expect(error?.description == "Audio timestamps are not usable")
}

@Test(arguments: [3.2, -4.75, 0.6, -0.3, 17.05, -41.2])
func syncRecoversKnownOffsetFromEncodedAudio(offset: Double) throws {
    let fixture = try SpeechFixture()
    defer { try? FileManager.default.removeItem(at: fixture.dir) }
    let result = try SubtitleSync.sync(media: fixture.audio, subtitles: fixture.subtitles(earlyBy: offset))
    #expect(abs(result.offset - offset) < 0.1, "got \(result.offset)")
}

@Test(arguments: ["anoisesrc=a=0.2:c=pink:d=60", "sine=frequency=300:d=60", "anullsrc=d=60"])
func syncFailsClearlyWithoutSpeech(source: String) throws {
    let fixture = try SpeechFixture(seconds: 60)
    defer { try? FileManager.default.removeItem(at: fixture.dir) }
    let flat = fixture.dir.appendingPathComponent("flat.mka")
    try SpeechFixture.encode(source, to: flat)
    #expect(throws: SubtitleSyncError.noSpeech) {
        try SubtitleSync.sync(media: flat, subtitles: fixture.subtitles(earlyBy: 2))
    }
}

@Test func syncReportsProgressAndHonoursCancellation() async throws {
    let fixture = try SpeechFixture(seconds: 60)
    defer { try? FileManager.default.removeItem(at: fixture.dir) }
    let subtitles = try fixture.subtitles(earlyBy: 1)
    let task = Task.detached {
        try SubtitleSync.sync(media: fixture.audio, subtitles: subtitles) { _ in
            withUnsafeCurrentTask { $0?.cancel() }
        }
    }
    await #expect(throws: CancellationError.self) { try await task.value }
}

/// The sign convention checked against mpv itself: after sync, the cue under a burst is on screen.
@MainActor
@Test func syncedDelayShowsTheMatchingCueInMPV() async throws {
    let fixture = try SpeechFixture()
    defer { try? FileManager.default.removeItem(at: fixture.dir) }
    let subtitles = try fixture.subtitles(earlyBy: 5.5)
    let result = try await Task.detached { try SubtitleSync.sync(media: fixture.audio, subtitles: subtitles) }.value

    let mpv = try MPVController(overrides: ["vo": "null", "ao": "null", "pause": "yes"])
    defer { mpv.shutdown() }
    var loaded = false
    mpv.onEvent { if $0 == .fileLoaded { loaded = true } }
    try mpv.load(fixture.audio)
    try await waitUntil { loaded }
    try mpv.command("sub-add", subtitles.path, "select")
    try mpv.setProperty("sub-delay", result.offset)
    let burst = fixture.bursts[10]
    try mpv.seek(to: (burst.start + burst.end) / 2)
    try await waitUntil { mpv.property("sub-text")?.string == burst.text }
}

@MainActor
@Test func nightModeSetsAndClearsTheAudioFilter() async throws {
    let media = try Fixtures.makeMKV(seconds: 4)
    defer { try? FileManager.default.removeItem(at: media.dir) }
    let mpv = try MPVController(overrides: ["vo": "null", "ao": "null", "pause": "yes"])
    defer { mpv.shutdown() }
    var problems: [String] = []
    mpv.onEvent { if case .log(let level, _, let text) = $0, level == "error" { problems.append(text) } }
    try mpv.load(media.mkv)
    try await waitUntil { mpv.duration > 0 }

    #expect(NightMode.filter == "@night:lavfi=[acompressor=threshold=0.05:ratio=4:attack=10:release=300:makeup=4]")
    #expect(!NightMode.isOn(mpv))
    try NightMode.set(true, on: mpv)
    try NightMode.set(true, on: mpv)
    let chain = try #require(mpv.property("af")?.array)
    #expect(chain.count == 1)
    #expect(chain.first?["label"]?.string == "night")
    #expect(chain.first?["name"]?.string == "lavfi")
    #expect(NightMode.isOn(mpv))

    try mpv.togglePause()
    try await waitUntil { mpv.position > 1 }
    #expect(problems.isEmpty, "\(problems)")

    try NightMode.set(false, on: mpv)
    #expect(mpv.property("af")?.array == [])
    #expect(!NightMode.isOn(mpv))
}
