import Foundation
import Testing
@testable import MurahCore

/// A fresh directory under the temp folder; tests never touch the real Application Support.
private func tempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("murah-library-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func writeFile(_ url: URL, bytes: Int, seed: UInt8) throws {
    try Data((0..<bytes).map { UInt8(truncatingIfNeeded: $0) &+ seed }).write(to: url)
}

private let sampleIdentity = FileIdentity(path: "/Shows/Example/Example.S01E01.mkv", size: 1000, partialHash: "ab")

// MARK: Store

@Test func storeRoundTrips() throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let library = try Library(store: LibraryStore(directory: dir))
    library.recordProgress(sampleIdentity, position: 300, duration: 1200, now: Date(timeIntervalSince1970: 1000))
    library.addBookmark(sampleIdentity, at: 42, name: "Twist")
    library.updateShow(for: sampleIdentity) {
        $0.subtitleLanguage = "eng"
        $0.subtitleDelay = -0.4
        $0.intro = TimeRange(start: 30, end: 115)
        $0.autoSkip = true
    }
    try library.save()

    let reloaded = try Library(store: LibraryStore(directory: dir))
    #expect(reloaded.data == library.data)
    #expect(reloaded.setAside == nil)
    #expect(reloaded.resumeStart(for: sampleIdentity) == 300)
    #expect(reloaded.show(for: sampleIdentity).intro == TimeRange(start: 30, end: 115))
}

@Test func storeLoadsOlderFileMissingNewerFields() throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = LibraryStore(directory: dir)
    let old = """
    {"schemaVersion":1,"files":[{"identity":{"path":"/a.mkv","size":5,"partialHash":"ff"},"position":60,"duration":600,"lastPlayed":0}]}
    """
    try Data(old.utf8).write(to: store.fileURL)

    let library = try Library(store: store)
    #expect(library.setAside == nil)
    #expect(library.data.shows.isEmpty)
    let record = try #require(library.data.files.first)
    #expect(record.bookmarks.isEmpty && !record.finished && record.position == 60)

    try library.save()
    let saved = String(decoding: try Data(contentsOf: store.fileURL), as: UTF8.self)
    #expect(saved.contains("\"bookmarks\":[]") && saved.contains("\"shows\":{}"))
}

@Test func storeSetsAsideNewerSchemaInsteadOfOverwriting() throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = LibraryStore(directory: dir)
    let newer = Data(#"{"schemaVersion":99,"files":"some future shape"}"#.utf8)
    try newer.write(to: store.fileURL)

    let library = try Library(store: store)
    let aside = try #require(library.setAside)
    #expect(aside.lastPathComponent.hasPrefix("library.v99-"))
    #expect(try Data(contentsOf: aside) == newer)
    #expect(library.data == LibraryData())
}

@Test func storeRecoversFromCorruptFile() throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = LibraryStore(directory: dir)
    let garbage = Data(#"{"schemaVersion":1,"files":[{"identity":"#.utf8)
    try garbage.write(to: store.fileURL)

    let library = try Library(store: store)
    let aside = try #require(library.setAside)
    #expect(aside.lastPathComponent.hasPrefix("library.corrupt-"))
    #expect(try Data(contentsOf: aside) == garbage)
    #expect(!FileManager.default.fileExists(atPath: store.fileURL.path))

    library.recordProgress(sampleIdentity, position: 100, duration: 1000)
    try library.save()
    #expect(try Library(store: store).resumeStart(for: sampleIdentity) == 100)
}

// MARK: Episodes

@Test(arguments: [
    ("Show.S01E02.1080p.mkv", EpisodeNumber(season: 1, episode: 2)),
    ("show s2e10 x264.mkv", EpisodeNumber(season: 2, episode: 10)),
    ("Show - 1x02 - Title.mp4", EpisodeNumber(season: 1, episode: 2)),
    ("Anime - Episode 7.mkv", EpisodeNumber(season: nil, episode: 7)),
    ("Anime EP12.mkv", EpisodeNumber(season: nil, episode: 12)),
])
func parsesEpisodeNumbers(name: String, expected: EpisodeNumber) {
    #expect(EpisodeNumber(fileName: name) == expected)
}

@Test func ignoresResolutionsAndPlainNames() {
    #expect(EpisodeNumber(fileName: "Movie.1920x1080.mkv") == nil)
    #expect(EpisodeNumber(fileName: "Holiday video.mov") == nil)
}

@Test func ordersEpisodesNaturally() {
    let names = ["Show E10.mkv", "Show E2.mkv", "Show E1.mkv", "Show.S02E01.mkv", "Show - S01E03 - Finale.mkv"]
    let urls = names.map { URL(fileURLWithPath: "/Shows/\($0)") }
    let sorted = Episodes.sorted(urls).map(\.lastPathComponent)
    #expect(sorted.firstIndex(of: "Show E2.mkv")! < sorted.firstIndex(of: "Show E10.mkv")!)
    #expect(Episodes.sorted(["clip 10.mp4", "clip 9.mp4", "clip 1.mp4"].map { URL(fileURLWithPath: "/v/\($0)") })
        .map(\.lastPathComponent) == ["clip 1.mp4", "clip 9.mp4", "clip 10.mp4"])

    let season = ["Show.S02E01.mkv", "Show - S01E10 - Finale.mkv", "Show.S01E02.mkv"].map { URL(fileURLWithPath: "/s/\($0)") }
    #expect(Episodes.sorted(season).map(\.lastPathComponent) == ["Show.S01E02.mkv", "Show - S01E10 - Finale.mkv", "Show.S02E01.mkv"])
    #expect(Episodes.next(after: season[2], in: season)?.lastPathComponent == "Show - S01E10 - Finale.mkv")
    #expect(Episodes.next(after: season[0], in: season) == nil)

    // Mixing numbered and unnumbered names must still give one consistent order.
    let mixed = ["Show E10.mkv", "Extras.mkv", "Show E2.mkv", "Behind the scenes.mkv"].map { URL(fileURLWithPath: "/m/\($0)") }
    let expected = ["Show E2.mkv", "Show E10.mkv", "Behind the scenes.mkv", "Extras.mkv"]
    #expect(Episodes.sorted(mixed).map(\.lastPathComponent) == expected)
    #expect(Episodes.sorted(mixed.reversed()).map(\.lastPathComponent) == expected)
}

// MARK: Resume

@Test func resumesOnlyOutsideTheEdges() {
    #expect(ResumePolicy.start(position: 20, duration: 1000) == nil)
    #expect(ResumePolicy.start(position: 30, duration: 1000) == 30)
    #expect(ResumePolicy.start(position: 950, duration: 1000) == 950)
    #expect(ResumePolicy.start(position: 960, duration: 1000) == nil)
    #expect(ResumePolicy.start(position: 100, duration: 0) == nil)
}

@Test func finishedFileDoesNotResumeOrContinue() throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let media = dir.appendingPathComponent("Example.S01E01.mkv")
    try writeFile(media, bytes: 10, seed: 1)
    let id = try FileIdentity(of: media)
    let library = try Library(store: LibraryStore(directory: dir.appendingPathComponent("store")))

    library.recordProgress(id, position: 400, duration: 1000)
    #expect(library.resumeStart(for: id) == 400)
    #expect(library.continueWatching().map(\.identity) == [id])

    library.recordProgress(id, position: 990, duration: 1000)
    #expect(library.record(for: id)?.finished == true)
    #expect(library.resumeStart(for: id) == nil)
    #expect(library.continueWatching().isEmpty)
}

// MARK: Bookmarks

@Test func bookmarksStaySortedAndJump() throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let library = try Library(store: LibraryStore(directory: dir))
    library.addBookmark(sampleIdentity, at: 300, name: "C")
    let first = library.addBookmark(sampleIdentity, at: 10, name: "A")
    library.addBookmark(sampleIdentity, at: 120, name: "B")
    let marks = library.bookmarks(for: sampleIdentity)
    #expect(marks.map(\.name) == ["A", "B", "C"])

    #expect(Library.bookmark(after: 10, in: marks)?.name == "B")
    #expect(Library.bookmark(after: 300, in: marks) == nil)
    #expect(Library.bookmark(before: 120.5, in: marks)?.name == "A")
    #expect(Library.bookmark(before: 200, in: marks)?.name == "B")

    library.renameBookmark(sampleIdentity, id: first.id, to: "Opening scene")
    library.deleteBookmark(sampleIdentity, id: marks[2].id)
    #expect(library.bookmarks(for: sampleIdentity).map(\.name) == ["Opening scene", "B"])
}

// MARK: Skip intro and credits

@Test(arguments: [
    ("Intro", SkipRange.Kind.intro), ("Opening", .intro), ("OP", .intro), ("Opening Credits", .intro),
    ("Credits", .credits), ("ED", .credits), ("Ending", .credits), ("End credits", .credits),
])
func detectsSkippableChapterNames(title: String, kind: SkipRange.Kind) {
    #expect(SkipRange.kind(ofChapterTitle: title) == kind)
}

@Test func ignoresOrdinaryChapterNames() {
    for title in ["Chapter 1", "Operation", "Education", "Prologue", "Edge", ""] {
        #expect(SkipRange.kind(ofChapterTitle: title) == nil, "\(title)")
    }
}

@Test func chapterRangesWinOverMarkedIntro() {
    let node = MPVNode.array([
        .map(["title": .string("Cold open"), "time": .double(0)]),
        .map(["title": .string("OP"), "time": .double(90)]),
        .map(["title": .string("Part A"), "time": .double(180)]),
        .map(["title": .string("ED"), "time": .double(1300)]),
    ])
    let chapters = Chapter.list(from: node)
    let ranges = SkipRange.resolve(chapters: chapters, duration: 1400, markedIntro: TimeRange(start: 5, end: 60))
    #expect(ranges == [
        SkipRange(kind: .intro, range: TimeRange(start: 90, end: 180)),
        SkipRange(kind: .credits, range: TimeRange(start: 1300, end: 1400)),
    ])
    #expect(ranges[0].contains(100) && !ranges[0].contains(179.8) && !ranges[0].contains(80))

    let fallback = SkipRange.resolve(chapters: [], duration: 1400, markedIntro: TimeRange(start: 5, end: 60))
    #expect(fallback == [SkipRange(kind: .intro, range: TimeRange(start: 5, end: 60))])
}

@Test func markedIntroAppliesToSiblingEpisode() throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let one = dir.appendingPathComponent("Example.S01E01.mkv"), two = dir.appendingPathComponent("Example.S01E02.mkv")
    try writeFile(one, bytes: 10, seed: 1)
    try writeFile(two, bytes: 10, seed: 2)
    let library = try Library(store: LibraryStore(directory: dir.appendingPathComponent("store")))
    library.updateShow(for: try FileIdentity(of: one)) { $0.intro = TimeRange(start: 12, end: 80) }
    #expect(library.show(for: try FileIdentity(of: two)).intro == TimeRange(start: 12, end: 80))
}

@MainActor
@Test func readsChapterListFromRealFile() async throws {
    let media = try Fixtures.makeMKV(seconds: 6)
    defer { try? FileManager.default.removeItem(at: media.dir) }
    let metadata = media.dir.appendingPathComponent("chapters.txt")
    try """
    ;FFMETADATA1
    [CHAPTER]
    TIMEBASE=1/1000
    START=0
    END=2000
    title=Opening
    [CHAPTER]
    TIMEBASE=1/1000
    START=2000
    END=6000
    title=Episode
    """.write(to: metadata, atomically: true, encoding: .utf8)
    let chaptered = media.dir.appendingPathComponent("chaptered.mkv")
    try Fixtures.run(Fixtures.ffmpeg(), [
        "-hide_banner", "-loglevel", "error", "-y", "-i", media.mkv.path, "-i", metadata.path,
        "-map", "0", "-map_metadata", "1", "-map_chapters", "1", "-c", "copy", chaptered.path,
    ])

    let mpv = try MPVController(overrides: ["vo": "null", "ao": "null", "pause": "yes"])
    defer { mpv.shutdown() }
    try mpv.load(chaptered)
    try await waitUntil { mpv.duration > 0 && (mpv.property("chapter-list")?.array?.count ?? 0) == 2 }
    let chapters = Chapter.list(from: try #require(mpv.property("chapter-list")))
    let ranges = SkipRange.fromChapters(chapters, duration: mpv.duration)
    #expect(ranges.count == 1)
    #expect(ranges.first?.kind == .intro)
    #expect(ranges.first.map { abs($0.range.end - 2) < 0.01 && $0.range.start == 0 } == true)
}

// MARK: Identity

@Test func identityFollowsRenameAndIgnoresCopies() throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let videos = dir.appendingPathComponent("videos")
    try FileManager.default.createDirectory(at: videos, withIntermediateDirectories: true)
    let original = videos.appendingPathComponent("download-123.mkv")
    try writeFile(original, bytes: 300 * 1024, seed: 7)
    let library = try Library(store: LibraryStore(directory: dir.appendingPathComponent("store")))
    library.recordProgress(try FileIdentity(of: original), position: 500, duration: 1000)
    library.addBookmark(try FileIdentity(of: original), at: 600, name: "Here")
    try library.save()

    let renamed = videos.appendingPathComponent("Example.S01E01.mkv")
    try FileManager.default.moveItem(at: original, to: renamed)
    let reloaded = try Library(store: library.store)
    let newID = try FileIdentity(of: renamed)
    #expect(reloaded.resumeStart(for: newID) == 500)
    #expect(reloaded.bookmarks(for: newID).map(\.name) == ["Here"])
    #expect(reloaded.record(for: newID)?.identity.path == newID.path)

    let copy = videos.appendingPathComponent("copy.mkv")
    try FileManager.default.copyItem(at: renamed, to: copy)
    #expect(reloaded.record(for: try FileIdentity(of: copy)) == nil)

    // Same size, different bytes in the sampled tail: a different file.
    var bytes = try Data(contentsOf: renamed)
    bytes[bytes.count - 1] &+= 1
    let edited = videos.appendingPathComponent("edited.mkv")
    try bytes.write(to: edited)
    try FileManager.default.removeItem(at: renamed)
    #expect(reloaded.record(for: try FileIdentity(of: edited)) == nil)

    try reloaded.save()
    #expect(try FileManager.default.contentsOfDirectory(atPath: videos.path).sorted() == ["copy.mkv", "edited.mkv"])
}
