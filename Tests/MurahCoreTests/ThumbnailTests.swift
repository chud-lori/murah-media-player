import CoreGraphics
import Foundation
import Testing
@testable import MurahCore

@Test func decodesThumbnailAtRequestedSize() async throws {
    let media = try Fixtures.makeMKV(seconds: 6)
    defer { try? FileManager.default.removeItem(at: media.dir) }

    let decoder = ThumbnailDecoder(url: media.mkv, width: 160)
    let thumbnail = try await decoder.thumbnail(at: 3)
    #expect(thumbnail.image.width == 160)
    #expect(thumbnail.image.height == 90)
    #expect(thumbnail.time <= 3)

    let again = try await decoder.thumbnail(at: 5)
    #expect(again.image.width == 160)

    // A time far beyond Int64 stream ticks used to trap converting the seek target.
    await #expect(throws: ThumbnailError.self) { try await decoder.thumbnail(at: 1e300) }
}

@Test func seeksToTheKeyframeBeforeTheTimeInATransportStream() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("murah-ts-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let ts = dir.appendingPathComponent("clip.ts")
    try Fixtures.run(Fixtures.ffmpeg(), [
        "-hide_banner", "-loglevel", "error", "-y",
        "-f", "lavfi", "-i", "testsrc2=size=320x180:rate=24:duration=6",
        "-c:v", "libx264", "-preset", "ultrafast", "-g", "24", "-pix_fmt", "yuv420p", ts.path,
    ])

    let thumbnail = try await ThumbnailDecoder(url: ts, width: 96).thumbnail(at: 3.5)
    #expect(thumbnail.time > 2.9 && thumbnail.time <= 3.5, "\(thumbnail.time)")
    #expect(thumbnail.image.width == 96 && thumbnail.image.height == 54)
}

@Test func keyframesFarApartDoNotEmptyTheFrameBeforeScaling() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("murah-gop-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let ts = dir.appendingPathComponent("sparse.ts")
    try Fixtures.run(Fixtures.ffmpeg(), [
        "-hide_banner", "-loglevel", "error", "-y",
        "-f", "lavfi", "-i", "testsrc2=size=64x36:rate=10:duration=110",
        "-c:v", "libx264", "-preset", "ultrafast", "-x264-params", "keyint=1000:min-keyint=1000:scenecut=0",
        "-pix_fmt", "yuv420p", ts.path,
    ])

    // Every backoff lands past the time here, which used to scale an emptied frame and trap.
    let thumbnail = try await ThumbnailDecoder(url: ts, width: 64).thumbnail(at: 35)
    #expect(thumbnail.image.width == 64 && thumbnail.image.height == 36)
}

@Test func reportsMissingVideoStream() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("murah-audio-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let audio = dir.appendingPathComponent("tone.mka")
    try Fixtures.run(Fixtures.ffmpeg(), [
        "-hide_banner", "-loglevel", "error", "-y",
        "-f", "lavfi", "-i", "sine=frequency=440:duration=1", "-c:a", "ac3", audio.path,
    ])

    let decoder = ThumbnailDecoder(url: audio, width: 160)
    await #expect(throws: ThumbnailError.self) { try await decoder.thumbnail(at: 0) }
}

// The fake decoders run on the main actor, so tests blocking cooperative threads cannot starve them.
@MainActor
@Test func burstOfRequestsDecodesOnlyTheLatest() async throws {
    let calls = DecodeLog()
    let provider = ThumbnailProvider(interval: 1, capacity: 10) { @MainActor time in
        calls.record(time)
        return Thumbnail(image: blankImage(), time: time)
    }
    for second in 0..<20 { provider.request(Double(second)) }
    try await waitUntil { provider.current != nil }
    #expect(calls.times == [19.5])
}

@MainActor
@Test func requestsDuringDecodeCollapseToTheLatest() async throws {
    let calls = DecodeLog()
    let provider = ThumbnailProvider(interval: 1, capacity: 10) { @MainActor time in
        calls.record(time)
        try await Task.sleep(for: .milliseconds(100))
        calls.finish()
        return Thumbnail(image: blankImage(), time: time)
    }
    provider.request(0)
    try await waitUntil { calls.times.count == 1 }
    for second in [10.0, 20, 30] { provider.request(second) }
    try await waitUntil { provider.current?.time == 30.5 }
    #expect(calls.times == [0.5, 30.5])
    #expect(calls.mostInFlight == 1)
}

@MainActor
@Test func cachesPerBucketAndEvictsTheOldest() async throws {
    let calls = DecodeLog()
    let provider = ThumbnailProvider(interval: 10, capacity: 2) { @MainActor time in
        calls.record(time)
        return Thumbnail(image: blankImage(), time: time)
    }
    for second in [1.0, 12, 25] {
        provider.request(second)
        try await waitUntil { provider.current?.time == (second / 10).rounded(.down) * 10 + 5 }
    }
    provider.request(29)
    #expect(provider.current?.time == 25)
    provider.request(3)
    try await waitUntil { provider.current?.time == 5 }
    #expect(calls.times == [5, 15, 25, 5])
}

@MainActor
@Test func stopsAfterFailure() async throws {
    let calls = DecodeLog()
    let provider = ThumbnailProvider(interval: 1, capacity: 10) { @MainActor time in
        calls.record(time)
        throw ThumbnailError(description: "No video to preview")
    }
    provider.request(1)
    try await waitUntil { provider.failure != nil }
    provider.request(2)
    try await Task.sleep(for: .milliseconds(50))
    #expect(calls.times == [1.5])
    #expect(provider.failure == "No video to preview")
}

@Test(arguments: [
    (0.0, 0.0, "0:00"),
    (5.4, 0, "0:05"),
    (65, 0, "1:05"),
    (3599, 0, "59:59"),
    (3723, 0, "1:02:03"),
    (5, 4000, "0:00:05"),
    (-3, 0, "0:00"),
    (.nan, 0, "0:00"),
    (1e300, 0, "99:59:59"),
])
func formatsTime(seconds: Double, duration: Double, expected: String) {
    #expect(Timeline.format(seconds, duration: duration) == expected)
}

@Test func mapsHoverPositionToTime() {
    #expect(Timeline.time(atX: 150, width: 300, duration: 120) == 60)
    #expect(Timeline.time(atX: 0, width: 300, duration: 120) == 0)
    #expect(Timeline.time(atX: -20, width: 300, duration: 120) == 0)
    #expect(Timeline.time(atX: 400, width: 300, duration: 120) == 120)
    #expect(Timeline.time(atX: 100, width: 0, duration: 120) == 0)
    #expect(Timeline.time(atX: 100, width: 300, duration: 0) == 0)
}

@Test func mapsMarkerTimeToPosition() {
    #expect(Timeline.x(forTime: 30, width: 400, duration: 120) == 100)
    #expect(Timeline.x(forTime: 120, width: 400, duration: 120) == 400)
    #expect(Timeline.x(forTime: 200, width: 400, duration: 120) == 400)
    #expect(Timeline.x(forTime: -5, width: 400, duration: 120) == 0)
    #expect(Timeline.x(forTime: 30, width: 400, duration: 0) == 0)
    #expect(Timeline.x(forTime: .infinity, width: 400, duration: 120) == 0)
    let x = Timeline.x(forTime: 47, width: 333, duration: 91)
    #expect(abs(Timeline.time(atX: x, width: 333, duration: 91) - 47) < 1e-9)
}

@Test func shortcutsAreUniqueAndCoverTheStandardKeys() {
    let all = PlayerAction.allCases.map(\.shortcut)
    #expect(Set(all).count == all.count)

    let expected: [PlayerAction: KeyShortcut] = [
        .togglePause: KeyShortcut(" "),
        .forward: KeyShortcut(KeyShortcut.right),
        .back: KeyShortcut(KeyShortcut.left),
        .jumpForward: KeyShortcut(KeyShortcut.right, .shift),
        .jumpBack: KeyShortcut(KeyShortcut.left, .shift),
        .faster: KeyShortcut("]"),
        .slower: KeyShortcut("["),
        .fullScreen: KeyShortcut("f"),
        .mute: KeyShortcut("m"),
        .screenshot: KeyShortcut("s"),
        .nextFrame: KeyShortcut("."),
        .previousFrame: KeyShortcut(","),
    ]
    for (action, shortcut) in expected { #expect(action.shortcut == shortcut, "\(action)") }

    // The foundation's App, File and Window menus already use these.
    let reserved = ["o", "w", "q", "h", "m"].map { KeyShortcut($0, .command) }
    #expect(Set(all).isDisjoint(with: reserved))
}

@MainActor
private final class DecodeLog {
    var times: [Double] = []
    var mostInFlight = 0
    private var inFlight = 0

    func record(_ time: Double) {
        times.append(time)
        inFlight += 1
        mostInFlight = max(mostInFlight, inFlight)
    }

    func finish() { inFlight -= 1 }
}

private func blankImage() -> CGImage {
    let context = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue)!
    return context.makeImage()!
}
