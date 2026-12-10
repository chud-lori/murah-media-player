import Foundation
import Testing
@testable import MurahCore

// MARK: Parsing

@Test func parsesSRTWithBOMCRLFAndTags() {
    let source = "\u{FEFF}1\r\n00:00:01,000 --> 00:00:02,500\r\n<i>Hello</i> {\\an8}there\r\n\r\n"
        + "2\r\n00:01:03.250 --> 00:01:05.000 X1:10 X2:20\r\nTwo\r\nlines\r\n\r\n"
        + "3\r\n00:00:09,000 --> 00:00:08,000\r\nEnds before it starts\r\n"
    let cues = SubtitleParser.parseSRT(source)
    #expect(cues == [
        SubtitleCue(start: 1, end: 2.5, text: "Hello there"),
        SubtitleCue(start: 63.25, end: 65, text: "Two\nlines"),
    ])
}

@Test func parsesSRTWithoutIndexLinesAndOutOfOrder() {
    let cues = SubtitleParser.parseSRT("00:00:05,000 --> 00:00:06,000\nLater\n\n00:00:01,000 --> 00:00:02,000\nEarlier\n")
    #expect(cues.map(\.text) == ["Earlier", "Later"])
}

@Test func parsesASSEventsWithCustomFieldOrder() {
    let source = """
    [Script Info]
    Title: Test

    [V4+ Styles]
    Format: Name, Fontname
    Style: Default,Arial

    [Events]
    Format: Layer, Style, Start, End, Name, MarginL, MarginR, MarginV, Effect, Text
    Dialogue: 0,Default,0:00:01.50,0:00:03.00,,0,0,0,,{\\i1}Hi,{\\i0} you\\Nthere
    Comment: 0,Default,0:00:04.00,0:00:05.00,,0,0,0,,Not shown
    Dialogue: 0,Default,1:02:03.04,1:02:04.00,,0,0,0,,Late\\hline
    """
    let cues = SubtitleParser.parseASS(source)
    #expect(cues == [
        SubtitleCue(start: 1.5, end: 3, text: "Hi, you\nthere"),
        SubtitleCue(start: 3723.04, end: 3724, text: "Late line"),
    ])
}

@Test func readsLatin1SubtitleFiles() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("murah-\(UUID().uuidString).srt")
    defer { try? FileManager.default.removeItem(at: url) }
    try Data("1\n00:00:01,000 --> 00:00:02,000\nCaf\u{E9}\n".data(using: .windowsCP1252)!).write(to: url)
    #expect(try SubtitleParser.parse(url).map(\.text) == ["Caf\u{E9}"])
}

// MARK: Track pickers

private func track(_ id: Int, _ type: String, selected: Bool = false, external: String? = nil,
                   title: String? = nil, lang: String? = nil, codec: String? = nil, channels: Int? = nil) -> MPVTrack {
    var node: [String: MPVNode] = ["id": .int(Int64(id)), "type": .string(type), "selected": .flag(selected)]
    if let external { node["external"] = .flag(true); node["external-filename"] = .string(external) }
    if let title { node["title"] = .string(title) }
    if let lang { node["lang"] = .string(lang) }
    if let codec { node["codec"] = .string(codec) }
    if let channels { node["demux-channel-count"] = .int(Int64(channels)) }
    return MPVTrack(node: .map(node))!
}

@Test func mapsTracksToPickerChoices() {
    let tracks = [
        track(1, "video", selected: true, codec: "h264"),
        track(1, "audio", lang: "jpn", codec: "eac3", channels: 6),
        track(2, "audio", selected: true, title: "Commentary", codec: "aac", channels: 2),
        track(1, "sub", title: "English", codec: "ass"),
        track(2, "sub", external: "/films/Show.S01E01.id.srt", title: "id.srt", codec: "subrip"),
    ]
    #expect(TrackChoice.choices(from: tracks, kind: .audio) == [
        TrackChoice(id: nil, title: "Off", isSelected: false),
        TrackChoice(id: 1, title: "jpn (eac3), 6 ch", isSelected: false),
        TrackChoice(id: 2, title: "Commentary (aac)", isSelected: true),
    ])
    #expect(TrackChoice.choices(from: tracks, kind: .sub) == [
        TrackChoice(id: nil, title: "Off", isSelected: true),
        TrackChoice(id: 1, title: "English (ass)", isSelected: false),
        TrackChoice(id: 2, title: "Show.S01E01.id.srt", isSelected: false),
    ])
    #expect(TrackChoice.choices(from: tracks, kind: .sub).map(\.propertyValue) == ["no", "1", "2"])
}

@MainActor
@Test func selectsSubtitleAndAudioTracksOnFixture() async throws {
    let media = try Fixtures.makeMKV(seconds: 4)
    defer { try? FileManager.default.removeItem(at: media.dir) }
    let mpv = try MPVController(overrides: ["vo": "null", "ao": "null", "pause": "yes"])
    defer { mpv.shutdown() }
    try mpv.load(media.mkv)
    try await waitUntil { mpv.tracks.filter { $0.kind == .sub }.count == 2 }

    let subs = TrackChoice.choices(from: mpv.tracks, kind: .sub)
    #expect(subs.map(\.title) == ["Off", "eng (ass)", "sample.srt"])
    try mpv.setProperty("sid", subs[1].propertyValue)
    try await waitUntil { TrackChoice.choices(from: mpv.tracks, kind: .sub)[1].isSelected }
    try mpv.setProperty("sid", subs[0].propertyValue)
    try await waitUntil { TrackChoice.choices(from: mpv.tracks, kind: .sub)[0].isSelected }

    let audio = TrackChoice.choices(from: mpv.tracks, kind: .audio)
    #expect(audio.count == 2 && audio[1].isSelected)
    try mpv.setProperty("aid", audio[0].propertyValue)
    try await waitUntil { TrackChoice.choices(from: mpv.tracks, kind: .audio)[0].isSelected }
}

// MARK: Sync maths on synthetic signals

/// Deterministic pseudo-random numbers so every run builds the same signals.
struct SeededRandom: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state
    }
}

/// Speech bursts of 0.6 to 3 s separated by 0.4 to 3 s pauses, like dialogue.
func speechBursts(seconds: Double, seed: UInt64) -> [SubtitleCue] {
    var random = SeededRandom(state: seed)
    var bursts: [SubtitleCue] = []
    var t = Double.random(in: 1...3, using: &random)
    while true {
        let length = Double.random(in: 0.6...3, using: &random)
        guard t + length < seconds - 0.5 else { return bursts }
        bursts.append(SubtitleCue(start: t, end: t + length, text: "Line \(bursts.count + 1)"))
        t += length + Double.random(in: 0.4...3, using: &random)
    }
}

private func frames(_ cues: [SubtitleCue], seconds: Double) -> [Bool] {
    (0..<Int(seconds * 100)).map { i in
        let t = Double(i) / 100
        return cues.contains { t >= $0.start && t < $0.end }
    }
}

private func shifted(_ cues: [SubtitleCue], by offset: Double) -> [SubtitleCue] {
    cues.map { SubtitleCue(start: $0.start + offset, end: $0.end + offset, text: $0.text) }
}

@Test func crossCorrelationMatchesDirectSum() {
    let a: [Float] = [0.5, -1, 2, 0, 3, -0.25, 1]
    let b: [Float] = [1, 0, -2, 0.5]
    let c = SubtitleSync.crossCorrelate(a, b)
    for k in -3...6 {
        let direct = b.indices.reduce(Float(0)) { sum, n in
            a.indices.contains(n + k) ? sum + a[n + k] * b[n] : sum
        }
        #expect(abs(c[(k + c.count) % c.count] - direct) < 1e-4, "lag \(k)")
    }
}

@Test(arguments: [0.0, 2.37, -3.7, 0.05, -18.42, 47.5])
func recoversOffsetFromSyntheticSignals(offset: Double) throws {
    let speech = speechBursts(seconds: 300, seed: 7)
    // Subtitles that are `offset` early need a sub-delay of +offset.
    let result = try SubtitleSync.offset(speech: frames(speech, seconds: 300), cues: shifted(speech, by: -offset))
    #expect(abs(result.offset - offset) < 0.015)
    #expect(result.score > 0.85)
}

@Test func toleratesSloppyCueTimingAndMissingLines() throws {
    let speech = speechBursts(seconds: 600, seed: 11)
    var random = SeededRandom(state: 3)
    // Real cue edges miss the speech by a few hundred milliseconds and some speech has no cue.
    let cues = speech.enumerated().compactMap { index, burst -> SubtitleCue? in
        guard index % 5 != 0 else { return nil }
        return SubtitleCue(start: burst.start + Double.random(in: -0.3...0.3, using: &random) - 6.4,
                           end: burst.end + Double.random(in: -0.4...0.4, using: &random) - 6.4, text: burst.text)
    }
    let result = try SubtitleSync.offset(speech: frames(speech, seconds: 600), cues: cues)
    #expect(abs(result.offset - 6.4) < 0.1)
}

@Test func dropsCuesWithNonFiniteOrHugeTimes() {
    let srt = """
    1
    inf --> nan
    Not a number

    2
    00:00:01,000 --> 1e300:00:00,000
    Far too long

    3
    00:00:01,000 --> 120:00:00,000
    Past any film

    4
    00:00:02,000 --> 00:00:03,000
    Kept

    """
    #expect(SubtitleParser.parseSRT(srt) == [SubtitleCue(start: 2, end: 3, text: "Kept")])
}

@Test func farOrInfiniteCuesDoNotStretchTheSubtitleSignal() throws {
    let speech = speechBursts(seconds: 120, seed: 8)
    let cues = speech + [
        SubtitleCue(start: 10, end: .infinity, text: ""), SubtitleCue(start: .nan, end: 5, text: ""),
        SubtitleCue(start: 359_000, end: 359_999, text: ""),
    ]
    let result = try SubtitleSync.offset(speech: frames(speech, seconds: 120), cues: cues)
    #expect(abs(result.offset) < 0.1, "got \(result.offset)")
}

@Test func subtitleSignalStopsAtTheSearchLimit() {
    let late = [SubtitleCue(start: 1, end: 2, text: ""), SubtitleCue(start: 359_000, end: 359_999, text: "")]
    let signal = SubtitleSync.signal(late, frameDuration: 0.01, limit: 18_000)
    #expect(signal.count == 18_000)
    #expect(signal[150] == 1 && signal[17_999] == 0)
}

@Test func failsWithoutSpeechOrCues() {
    let cues = speechBursts(seconds: 60, seed: 1)
    #expect(throws: SubtitleSyncError.noSpeech) {
        try SubtitleSync.offset(speech: Array(repeating: false, count: 6000), cues: cues)
    }
    #expect(throws: SubtitleSyncError.noCues) {
        try SubtitleSync.offset(speech: frames(cues, seconds: 60), cues: [])
    }
}

@Test func refusesToGuessWhenSubtitlesBelongToOtherAudio() {
    let speech = speechBursts(seconds: 300, seed: 21)
    let unrelated = speechBursts(seconds: 300, seed: 99)
    #expect(throws: SubtitleSyncError.noMatch) {
        try SubtitleSync.offset(speech: frames(speech, seconds: 300), cues: unrelated)
    }
}

@Test func refusesOffsetsBeyondTheSearchWindow() {
    let speech = speechBursts(seconds: 400, seed: 5)
    #expect(throws: SubtitleSyncError.noMatch) {
        try SubtitleSync.offset(speech: frames(speech, seconds: 400), cues: shifted(speech, by: -90))
    }
}
