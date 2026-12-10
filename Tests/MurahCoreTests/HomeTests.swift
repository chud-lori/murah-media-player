import CoreGraphics
import Foundation
import Testing
@testable import MurahCore

private let windowSizes = [
    CGSize(width: 480, height: 270),
    CGSize(width: 320, height: 180),
    CGSize(width: 960, height: 540),
    CGSize(width: 1920, height: 1080),
    CGSize(width: 2560, height: 600),
    CGSize(width: 500, height: 1200),
]

private func item(_ name: String, position: Double = 600, duration: Double = 1800) -> HomeItem {
    HomeItem(id: name, url: URL(fileURLWithPath: "/Movies/\(name).mkv"), title: name,
             position: position, duration: duration, thumbnail: nil)
}

/// Every frame sits inside the window below the title bar, and no two overlap.
private func expectSeparateFrames(_ frames: [CGRect], in size: CGSize) {
    let usable = CGRect(x: 0, y: OverlayLayout.titleBarHeight, width: size.width, height: size.height - OverlayLayout.titleBarHeight)
    for (index, frame) in frames.enumerated() {
        #expect(usable.contains(frame), "\(frame) leaves \(usable)")
        for other in frames[(index + 1)...] {
            #expect(!frame.intersects(other), "\(frame) overlaps \(other)")
        }
    }
}

/// A fake feed that records refreshes, standing in for the library's provider.
@MainActor
private final class FakeHomeFeed: HomeFeedProviding {
    var continueWatching: [HomeItem] = []
    var recent: [HomeItem] = []
    var onChange: (() -> Void)?
    private(set) var refreshes = 0

    func refresh() {
        refreshes += 1
        onChange?()
    }
}

// MARK: Empty state

@Test(arguments: windowSizes)
func emptyHomeFitsWithoutOverlapping(size: CGSize) {
    let layout = HomeEmptyLayout(size: size)
    expectSeparateFrames([layout.icon, layout.title, layout.dropZone, layout.hint].compactMap { $0 }, in: size)
    #expect(layout.dropZone.midX == size.width / 2)
    #expect(layout.dropZone.height >= HomeEmptyLayout.minimumDropZoneHeight)
}

@Test(arguments: [CGSize(width: 960, height: 540), CGSize(width: 1920, height: 1080), CGSize(width: 500, height: 1200)])
func emptyHomeIsCentredInTheWindow(size: CGSize) throws {
    let layout = HomeEmptyLayout(size: size)
    let icon = try #require(layout.icon)
    let hint = try #require(layout.hint)
    #expect(icon.midX == size.width / 2)
    #expect((icon.minY + hint.maxY) / 2 == size.height / 2)
    #expect(icon.width == HomeEmptyLayout.iconSize)
}

@Test func emptyHomeShowsTheFullDropZoneInTheDefaultWindow() {
    #expect(HomeEmptyLayout(size: CGSize(width: 960, height: 540)).dropZone.size == HomeEmptyLayout.maximumDropZone)
}

@Test func emptyHomeDropsTheIconBeforeTheNameAtTheMinimumWindow() throws {
    let layout = HomeEmptyLayout(size: CGSize(width: 480, height: 270))
    #expect(layout.icon == nil)
    let title = try #require(layout.title)
    let hint = try #require(layout.hint)
    #expect(layout.dropZone.width == 440)
    #expect((title.minY + hint.maxY) / 2 == 135)
}

// MARK: With history

@Test(arguments: windowSizes, [(1, 0), (3, 10), (8, 10), (0, 10), (8, 1)])
func historyHomeFitsWithoutOverlapping(size: CGSize, counts: (continueCount: Int, recentCount: Int)) {
    let layout = HomeHistoryLayout(size: size, continueCount: counts.continueCount, recentCount: counts.recentCount)
    let frames = [layout.continueHeader, layout.cardRow, layout.recentHeader, layout.hint].compactMap { $0 } + layout.recentRows
    expectSeparateFrames(frames, in: size)
    #expect(layout.recentRows.count <= counts.recentCount)
    #expect((layout.cardRow != nil) == (counts.continueCount > 0))
    if let row = layout.cardRow {
        #expect(row.midX == size.width / 2)
        #expect(layout.cardSize.height == row.height)
        #expect(layout.cardSize.width > 0 && layout.cardSize.width <= row.width)
    }
}

@Test func historyHomeIsCentredAndShowsEverythingInTheDefaultWindow() throws {
    let size = CGSize(width: 960, height: 540)
    let layout = HomeHistoryLayout(size: size, continueCount: 3, recentCount: 4)
    let header = try #require(layout.continueHeader)
    let hint = try #require(layout.hint)
    #expect(layout.recentRows.count == 4)
    #expect((header.minY + hint.maxY) / 2 == size.height / 2)
}

@Test func historyHomeKeepsCardsAndTheDropHintAtTheMinimumWindow() throws {
    let layout = HomeHistoryLayout(size: CGSize(width: 480, height: 270), continueCount: 8, recentCount: 10)
    let row = try #require(layout.cardRow)
    #expect(layout.hint != nil)
    #expect(layout.cardSize.width >= HomeHistoryLayout.smallestCardWidth)
    #expect(row.width == 440)
}

@Test func cardsFillTheRowWhenTheyAllFit() {
    // 920 points hold four 200-point cards with 16-point gaps.
    #expect(HomeHistoryLayout.cardWidth(rowWidth: 920, count: 2) == 218)
    #expect(HomeHistoryLayout.cardWidth(rowWidth: 920, count: 4) == 218)
}

@Test func scrollingCardsLeavePartOfTheNextCardInView() {
    let width = HomeHistoryLayout.cardWidth(rowWidth: 920, count: 8)
    let visible = (920 + HomeHistoryLayout.cardGap) / (width + HomeHistoryLayout.cardGap)
    #expect(width >= HomeHistoryLayout.minimumCardWidth)
    #expect(visible.truncatingRemainder(dividingBy: 1) > 0.2)
}

@Test func cardsStayWithinTheirMaximumAndShowAPeekWhenNarrow() {
    #expect(HomeHistoryLayout.cardWidth(rowWidth: 1040, count: 1) <= HomeHistoryLayout.maximumCardWidth)
    #expect(HomeHistoryLayout.cardWidth(rowWidth: 280, count: 8) < 280 - HomeHistoryLayout.cardGap)
}

// MARK: Content

@MainActor
@Test func homeIsEmptyWithoutHistory() {
    let feed = FakeHomeFeed()
    feed.refresh()
    #expect(feed.refreshes == 1)
    #expect(HomeContent(continueWatching: feed.continueWatching, recent: feed.recent, fileExists: { _ in true }) == .empty)
}

@MainActor
@Test func homeIsEmptyWhenEveryFileIsMissing() {
    let feed = FakeHomeFeed()
    feed.continueWatching = [item("a")]
    feed.recent = [item("b")]
    #expect(HomeContent(continueWatching: feed.continueWatching, recent: feed.recent, fileExists: { _ in false }) == .empty)
}

@MainActor
@Test func homeShowsHistoryWithoutMissingFilesOrRepeats() {
    let feed = FakeHomeFeed()
    feed.continueWatching = [item("a"), item("gone")]
    feed.recent = [item("a"), item("b"), item("gone")]
    let content = HomeContent(continueWatching: feed.continueWatching, recent: feed.recent, fileExists: { $0.lastPathComponent != "gone.mkv" })
    #expect(content == .history(continueWatching: [item("a")], recent: [item("b")]))
}

@Test func homeChecksFilesOnDiskByDefault() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("murah-home-\(UUID().uuidString).mkv")
    try Data([0]).write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    let present = HomeItem(id: "present", url: file, title: "present", position: 1, duration: 2, thumbnail: nil)
    let remote = HomeItem(id: "remote", url: URL(string: "https://example.com/a.mkv")!, title: "remote", position: 1, duration: 2, thumbnail: nil)
    #expect(HomeContent(continueWatching: [present, item("missing")], recent: [remote]) == .history(continueWatching: [present], recent: []))
}

// MARK: Time left

@Test func formatsTimeLeft() {
    #expect(Timeline.timeLeft(position: 600, duration: 1320) == "12 min left")
    #expect(Timeline.timeLeft(position: 600, duration: 1290) == "12 min left")
    #expect(Timeline.timeLeft(position: 0, duration: 3900) == "1 hr 5 min left")
    #expect(Timeline.timeLeft(position: 0, duration: 7200) == "2 hr left")
    #expect(Timeline.timeLeft(position: 1170, duration: 1200) == "Watched")
    #expect(Timeline.timeLeft(position: 1140, duration: 1200) == "1 min left")
    #expect(Timeline.timeLeft(position: 100, duration: 0) == nil)
    #expect(Timeline.timeLeft(position: .nan, duration: 100) == nil)
    #expect(Timeline.timeLeft(position: 0, duration: .infinity) == nil)
    #expect(Timeline.timeLeft(position: 0, duration: 1e300) == "100 hr left")
}
