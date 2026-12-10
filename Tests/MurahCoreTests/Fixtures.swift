import Foundation

/// Builds the case the Electron player failed on: MKV with H.264, AC3 and an embedded ASS
/// subtitle, plus a sidecar SRT that mpv should auto-load.
enum Fixtures {
    struct Media {
        let dir: URL
        let mkv: URL
        let srt: URL
    }

    static let srtText = """
    1
    00:00:01,000 --> 00:00:02,500
    Hello from SRT

    2
    00:00:03,000 --> 00:00:04,500
    Second line

    """

    static func makeMKV(seconds: Int = 6) throws -> Media {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("murah-fixture-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let embedded = dir.appendingPathComponent("embedded.srt")
        let mkv = dir.appendingPathComponent("sample.mkv")
        let srt = dir.appendingPathComponent("sample.srt")
        try srtText.write(to: embedded, atomically: true, encoding: .utf8)
        try srtText.write(to: srt, atomically: true, encoding: .utf8)
        try run(ffmpeg(), [
            "-hide_banner", "-loglevel", "error", "-y",
            "-f", "lavfi", "-i", "testsrc2=size=320x180:rate=24:duration=\(seconds)",
            "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000:duration=\(seconds)",
            "-i", embedded.path,
            "-map", "0:v", "-map", "1:a", "-map", "2:s",
            "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p",
            "-c:a", "ac3", "-c:s", "ass",
            "-metadata:s:s:0", "language=eng",
            mkv.path,
        ])
        return Media(dir: dir, mkv: mkv, srt: srt)
    }

    static func ffmpeg() throws -> String {
        let candidates = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"]
        guard let path = candidates.first(where: FileManager.default.isExecutableFile(atPath:)) else {
            throw FixtureError("ffmpeg not found; run `brew install mpv` (pulls ffmpeg)")
        }
        return path
    }

    static func run(_ tool: String, _ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw FixtureError("\(tool) exited \(p.terminationStatus)") }
    }

    struct FixtureError: Error, CustomStringConvertible {
        let description: String
        init(_ d: String) { description = d }
    }
}

/// Polls on the main actor until `condition` holds or the timeout passes.
@MainActor
func waitUntil(timeout: Duration = .seconds(10), _ condition: @MainActor () -> Bool) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now + timeout
    while !condition() {
        guard clock.now < deadline else { throw Fixtures.FixtureError("timed out") }
        try await Task.sleep(for: .milliseconds(20))
    }
}
