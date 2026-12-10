import Foundation
import ImageIO
import Testing
@testable import MurahCore

/// A fresh directory under the temp folder; tests never touch the real Application Support.
private func tempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("murah-home-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

/// Small distinct files, so each gets its own identity.
private func makeVideos(_ count: Int, in dir: URL) throws -> [(url: URL, identity: FileIdentity)] {
    try (0..<count).map { index in
        let url = dir.appendingPathComponent("Episode \(index).mkv")
        try Data("video \(index)".utf8).write(to: url)
        return (url, try FileIdentity(of: url))
    }
}

private func at(_ seconds: Double) -> Date { Date(timeIntervalSince1970: seconds) }

/// Records every render request and returns a stand-in JPEG.
private actor RenderLog {
    private(set) var positions: [Double] = []

    func render(_ position: Double) -> Data {
        positions.append(position)
        return Data([0xFF, 0xD8, 0xFF, 0xD9])
    }
}

private func fakeCache(_ dir: URL, log: RenderLog) -> ThumbnailCache {
    ThumbnailCache(directory: dir) { _, position in await log.render(position) }
}

// MARK: Feed

@MainActor
@Test func feedListsNewestFirstWithinLimits() throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let videos = try makeVideos(12, in: dir)
    let library = try Library(store: LibraryStore(directory: dir.appendingPathComponent("store")))
    for (index, video) in videos.enumerated() {
        library.recordProgress(video.identity, position: index == 11 ? 1000 : 400, duration: 1000, now: at(Double(index)))
    }
    let feed = HomeFeed(library: library, thumbnails: fakeCache(dir.appendingPathComponent("thumbs"), log: RenderLog()))
    var changes = 0
    feed.onChange = { changes += 1 }
    feed.refresh()

    #expect(feed.continueWatching.map(\.title) == (3...10).reversed().map { "Episode \($0)" })
    #expect(feed.recent.map(\.title) == (2...11).reversed().map { "Episode \($0)" })
    #expect(feed.recent.first?.progress == 1)
    #expect(feed.continueWatching.first?.id == videos[10].identity.path)
    #expect(changes == 1)
}

@MainActor
@Test func feedIsEmptyWithoutHistory() throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let library = try Library(store: LibraryStore(directory: dir))
    let feed = HomeFeed(library: library, thumbnails: fakeCache(dir.appendingPathComponent("thumbs"), log: RenderLog()))
    var changes = 0
    feed.onChange = { changes += 1 }
    feed.refresh()
    #expect(feed.continueWatching.isEmpty && feed.recent.isEmpty)
    #expect(changes == 0)
}

@MainActor
@Test func recentShowsEachPathOnce() throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let video = try #require(try makeVideos(1, in: dir).first)
    let path = video.identity.path
    let store = LibraryStore(directory: dir.appendingPathComponent("store"))
    try FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
    // Two records for one path, as an older or hand-edited store can hold.
    let json = """
    {"schemaVersion":1,"files":[
    {"identity":{"path":\(String(reflecting: path)),"size":1,"partialHash":"aa"},"position":100,"duration":1000,"lastPlayed":10},
    {"identity":{"path":\(String(reflecting: path)),"size":2,"partialHash":"bb"},"position":500,"duration":1000,"lastPlayed":20}]}
    """
    try Data(json.utf8).write(to: store.fileURL)
    let library = try Library(store: store)
    #expect(library.data.files.count == 2)

    let feed = HomeFeed(library: library, thumbnails: fakeCache(dir.appendingPathComponent("thumbs"), log: RenderLog()))
    feed.refresh()
    #expect(feed.recent.map(\.position) == [500])
    #expect(feed.continueWatching.map(\.position) == [500])
}

@MainActor
@Test func openingAFileListsItInRecentAndKeepsItsPosition() throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let videos = try makeVideos(2, in: dir)
    let store = LibraryStore(directory: dir.appendingPathComponent("store"))
    let library = try Library(store: store)
    library.recordProgress(videos[0].identity, position: 400, duration: 1000, now: at(1))
    library.recordOpen(videos[1].identity, now: at(2))
    try library.save()

    let feed = HomeFeed(library: library, thumbnails: fakeCache(dir.appendingPathComponent("thumbs"), log: RenderLog()))
    feed.refresh()
    #expect(feed.recent.map(\.url) == [videos[1].url, videos[0].url])
    #expect(feed.recent.first?.position == 0)
    #expect(feed.continueWatching.map(\.url) == [videos[0].url])

    library.recordOpen(videos[0].identity, now: at(3))
    feed.refresh()
    #expect(feed.recent.map(\.url) == [videos[0].url, videos[1].url])
    #expect(feed.recent.first?.position == 400)
    #expect(feed.recent.first?.duration == 1000)
    #expect(library.resumeStart(for: videos[0].identity) == 400)
    #expect(try Library(store: store).recentlyPlayed().map(\.identity) == [videos[1].identity, videos[0].identity])
}

@MainActor
@Test func missingFilesAreHidden() throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let videos = try makeVideos(2, in: dir)
    let library = try Library(store: LibraryStore(directory: dir.appendingPathComponent("store")))
    for (index, video) in videos.enumerated() {
        library.recordProgress(video.identity, position: 400, duration: 1000, now: at(Double(index)))
    }
    try FileManager.default.removeItem(at: videos[1].url)

    let feed = HomeFeed(library: library, thumbnails: fakeCache(dir.appendingPathComponent("thumbs"), log: RenderLog()))
    feed.refresh()
    #expect(feed.continueWatching.map(\.url) == [videos[0].url])
    #expect(feed.recent.map(\.url) == [videos[0].url])
}

@Test(arguments: [
    (position: 300.0, duration: 1200.0, expected: 0.25),
    (position: 1500, duration: 1200, expected: 1),
    (position: -5, duration: 1200, expected: 0),
    (position: 300, duration: 0, expected: 0),
])
func clampsProgress(position: Double, duration: Double, expected: Double) {
    let item = HomeItem(id: "a", url: URL(fileURLWithPath: "/a.mkv"), title: "a", position: position, duration: duration, thumbnail: nil)
    #expect(item.progress == expected)
}

@MainActor
@Test func clearEmptiesRecentButKeepsResumeAndLaterFiles() throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let videos = try makeVideos(3, in: dir)
    let store = LibraryStore(directory: dir.appendingPathComponent("store"))
    let library = try Library(store: store)
    library.recordProgress(videos[0].identity, position: 400, duration: 1000, now: at(1))
    library.recordProgress(videos[1].identity, position: 990, duration: 1000, now: at(2))
    library.clearRecent(now: at(3))

    let feed = HomeFeed(library: library, thumbnails: fakeCache(dir.appendingPathComponent("thumbs"), log: RenderLog()))
    feed.refresh()
    #expect(feed.recent.isEmpty)
    #expect(feed.continueWatching.map(\.url) == [videos[0].url])
    #expect(library.resumeStart(for: videos[0].identity) == 400)

    library.recordProgress(videos[2].identity, position: 400, duration: 1000, now: at(4))
    try library.save()
    feed.refresh()
    #expect(feed.recent.map(\.url) == [videos[2].url])

    let reloaded = try Library(store: store)
    #expect(reloaded.recentlyPlayed().map(\.identity) == [videos[2].identity])
}

// MARK: Open Recent

@Test func recentMenuNamesFoldersOnlyWhenFileNamesCollide() {
    let urls = [
        "/Videos/Show A/Episode 1.mkv",
        "/Videos/Show B/Episode 1.mkv",
        "/Videos/Show A/Episode 2.mkv",
        "/TV/Show C/Season 1/Pilot.mkv",
        "/TV/Show D/Season 1/Pilot.mkv",
        "/Season 1/Pilot.mkv",
        "/Pilot.mkv",
    ].map { URL(fileURLWithPath: $0) }
    #expect(RecentMenu.titles(for: urls) == [
        "Episode 1.mkv · Show A",
        "Episode 1.mkv · Show B",
        "Episode 2.mkv",
        "Pilot.mkv · Show C/Season 1",
        "Pilot.mkv · Show D/Season 1",
        "Pilot.mkv · Season 1",
        "Pilot.mkv",
    ])
    #expect(RecentMenu.titles(for: []).isEmpty)
}

// MARK: Thumbnails

@Test func thumbnailRegeneratesOnlyAfterMovingMoreThan30Seconds() async throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let log = RenderLog()
    let cache = fakeCache(dir, log: log)
    let video = URL(fileURLWithPath: "/Videos/a.mkv")

    #expect(try await cache.update(key: "a", video: video, position: 100))
    #expect(try await cache.update(key: "a", video: video, position: 125) == false)
    #expect(try await cache.update(key: "a", video: video, position: 70) == false)
    #expect(try await cache.update(key: "a", video: video, position: 130.5))
    #expect(try await cache.update(key: "a", video: video, position: 100.5) == false)
    #expect(try await cache.update(key: "a", video: video, position: 100))
    #expect(await log.positions == [100, 130.5, 100])
}

@Test func evictionKeepsTheNewest200Files() async throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    for index in 0..<ThumbnailCache.capacity {
        let file = dir.appendingPathComponent("old-\(index).jpg")
        try Data([0]).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: at(Double(1000 + index))], ofItemAtPath: file.path)
    }
    let unrelated = dir.appendingPathComponent("notes.txt")
    try Data([0]).write(to: unrelated)
    try FileManager.default.setAttributes([.modificationDate: at(0)], ofItemAtPath: unrelated.path)

    let cache = fakeCache(dir, log: RenderLog())
    #expect(try await cache.update(key: "new", video: URL(fileURLWithPath: "/Videos/new.mkv"), position: 10))

    let names = Set(try FileManager.default.contentsOfDirectory(atPath: dir.path))
    #expect(names.filter { $0.hasSuffix(".jpg") }.count == 200)
    #expect(!names.contains("old-0.jpg"))
    #expect(names.contains("old-1.jpg"))
    #expect(names.contains(cache.fileURL(for: "new").lastPathComponent))
    #expect(names.contains("notes.txt"))
}

@MainActor
@Test func thumbnailIsWrittenOnlyUnderTheCacheDirectory() async throws {
    let media = try Fixtures.makeMKV(seconds: 6)
    defer { try? FileManager.default.removeItem(at: media.dir) }
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let videoFolder = Set(try FileManager.default.contentsOfDirectory(atPath: media.dir.path))

    let library = try Library(store: LibraryStore(directory: dir))
    library.recordProgress(try FileIdentity(of: media.mkv), position: 3, duration: 6)
    let feed = HomeFeed(library: library)
    feed.refresh()
    try await waitUntil { feed.continueWatching.first?.thumbnail != nil }

    let thumbnail = try #require(feed.continueWatching.first?.thumbnail)
    #expect(thumbnail.deletingLastPathComponent().standardizedFileURL == dir.appendingPathComponent("thumbs").standardizedFileURL)
    #expect(Set(try FileManager.default.contentsOfDirectory(atPath: media.dir.path)) == videoFolder)
    let source = try #require(CGImageSourceCreateWithURL(thumbnail as CFURL, nil))
    #expect(CGImageSourceGetType(source) as String? == "public.jpeg")
    #expect(CGImageSourceCreateImageAtIndex(source, 0, nil)?.width == 320)
}
