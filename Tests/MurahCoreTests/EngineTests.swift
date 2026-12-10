import Foundation
import Testing
@testable import MurahCore

@Test func librariesLink() {
    #expect(MPVLinkCheck.clientAPIVersion() >= 0x0002_0000)
    #expect(MPVLinkCheck.avformatVersion() > 0)
}

@MainActor
@Test func playsMKVWithEmbeddedASSAndSidecarSRT() async throws {
    let media = try Fixtures.makeMKV(seconds: 6)
    defer { try? FileManager.default.removeItem(at: media.dir) }

    let mpv = try MPVController(overrides: ["vo": "null", "ao": "null", "pause": "yes"])
    defer { mpv.shutdown() }

    var loaded = false
    mpv.onEvent { if $0 == .fileLoaded { loaded = true } }
    try mpv.load(media.mkv)
    try await waitUntil { loaded && mpv.duration > 0 && mpv.tracks.count >= 4 }

    #expect(abs(mpv.duration - 6) < 0.5)
    #expect(mpv.path == media.mkv.path)

    let video = mpv.tracks.filter { $0.kind == .video }
    let audio = mpv.tracks.filter { $0.kind == .audio }
    let subs = mpv.tracks.filter { $0.kind == .sub }
    #expect(video.map(\.codec) == ["h264"])
    #expect(audio.map(\.codec) == ["ac3"])
    #expect(subs.contains { $0.codec == "ass" && !$0.isExternal && $0.lang == "eng" })
    #expect(subs.contains { $0.codec == "subrip" && $0.isExternal && $0.externalFilename == media.srt.path })

    try mpv.seek(to: 3)
    try await waitUntil { !mpv.isSeeking && abs(mpv.position - 3) < 0.05 }
    #expect(mpv.property("time-pos")?.double.map { abs($0 - 3) < 0.05 } == true)

    try mpv.setProperty("sid", Int(subs.first { $0.isExternal }!.id))
    try await waitUntil { mpv.tracks.contains { $0.kind == .sub && $0.isExternal && $0.isSelected } }
    try mpv.setProperty("sub-delay", 1.5)
    #expect(mpv.property("sub-delay")?.double == 1.5)

    try mpv.togglePause()
    try await waitUntil { !mpv.isPaused }
}

@MainActor
@Test func appliesPerFileOptions() async throws {
    let media = try Fixtures.makeMKV(seconds: 6)
    defer { try? FileManager.default.removeItem(at: media.dir) }
    let mpv = try MPVController(overrides: ["vo": "null", "ao": "null", "pause": "yes"])
    defer { mpv.shutdown() }

    try mpv.load(media.mkv, options: ["start": "2", "force-media-title": "Show, S01E01 = pilot"])
    try await waitUntil { mpv.duration > 0 && abs(mpv.position - 2) < 0.1 }
    #expect(mpv.mediaTitle == "Show, S01E01 = pilot")
}

@MainActor
@Test func reportsErrorForMissingFile() async throws {
    let mpv = try MPVController(overrides: ["vo": "null", "ao": "null"])
    defer { mpv.shutdown() }
    try mpv.load(URL(fileURLWithPath: "/nonexistent/clip.mkv"))
    try await waitUntil { mpv.lastEndReason == .error }
}

@MainActor
@Test func ignoresReferencesInsideMediaAndRefusesCallsAfterShutdown() throws {
    let mpv = try MPVController(overrides: ["vo": "null", "ao": "null"])
    #expect(mpv.property("access-references")?.bool == false)
    mpv.shutdown()
    #expect(mpv.property("pause") == nil)
    #expect(throws: MPVError.self) { try mpv.command("stop") }
    #expect(throws: MPVError.self) { try mpv.setProperty("pause", true) }
}

@MainActor
@Test func rejectsUnknownOption() {
    #expect(throws: MPVError.self) { try MPVController(overrides: ["no-such-option": "1"]) }
}
