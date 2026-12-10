import Foundation

public struct HomeItem: Sendable, Equatable, Identifiable {
    public let id: String            // stable: the library record key
    public let url: URL
    public let title: String         // display name, extension removed
    public let position: Double      // seconds
    public let duration: Double      // seconds, 0 if unknown
    public let thumbnail: URL?       // cached JPEG in Application Support, nil until generated
    public var progress: Double { duration > 0 ? min(max(position / duration, 0), 1) : 0 }

    public init(id: String, url: URL, title: String, position: Double, duration: Double, thumbnail: URL?) {
        self.id = id
        self.url = url
        self.title = title
        self.position = position
        self.duration = duration
        self.thumbnail = thumbnail
    }
}

public protocol HomeFeedProviding: AnyObject {
    @MainActor var continueWatching: [HomeItem] { get }   // unfinished, files that still exist, newest first, max 8
    @MainActor var recent: [HomeItem] { get }             // most recent opens incl. finished, max 10, deduped
    @MainActor func refresh()                             // re-reads the store and schedules missing thumbnails off-main
    @MainActor var onChange: (() -> Void)? { get set }    // called on main when lists or thumbnails change
}

/// The home screen lists, read from the library. A regenerated thumbnail keeps its URL, so views
/// reload images on every `onChange`.
@MainActor
public final class HomeFeed: HomeFeedProviding {
    public private(set) var continueWatching: [HomeItem] = []
    public private(set) var recent: [HomeItem] = []
    public var onChange: (() -> Void)?

    private let library: Library
    private let thumbnails: ThumbnailCache
    private var pending: [HomeItem] = []
    private var isGenerating = false
    /// Files the decoder could not read, so each refresh does not retry them.
    private var failed: Set<String> = []

    public init(library: Library, thumbnails: ThumbnailCache) {
        self.library = library
        self.thumbnails = thumbnails
    }

    /// Thumbnails go in `thumbs` beside the library file in Application Support.
    public convenience init(library: Library) {
        self.init(library: library, thumbnails: ThumbnailCache(directory: library.store.directory.appendingPathComponent("thumbs", isDirectory: true)))
    }

    public func refresh() {
        publish(force: false)
        var queued: Set<String> = []
        pending = (continueWatching + recent).filter { !failed.contains($0.id) && queued.insert($0.id).inserted }
        guard !isGenerating, !pending.isEmpty else { return }
        isGenerating = true
        Task { await generateThumbnails() }
    }

    /// One decode at a time; a refresh meanwhile replaces the queue instead of adding to it.
    private func generateThumbnails() async {
        while !pending.isEmpty {
            let item = pending.removeFirst()
            do {
                if try await thumbnails.update(key: item.id, video: item.url, position: item.position) { publish(force: true) }
            } catch {
                failed.insert(item.id)
            }
        }
        isGenerating = false
    }

    private func publish(force: Bool) {
        let watching = library.continueWatching().map(item)
        let recent = library.recentlyPlayed().map(item)
        guard force || watching != continueWatching || recent != self.recent else { return }
        continueWatching = watching
        self.recent = recent
        onChange?()
    }

    private func item(_ record: FileRecord) -> HomeItem {
        let url = URL(fileURLWithPath: record.identity.path)
        let thumbnail = thumbnails.fileURL(for: record.identity.path)
        return HomeItem(
            id: record.identity.path, url: url, title: url.deletingPathExtension().lastPathComponent,
            position: record.position, duration: record.duration,
            thumbnail: FileManager.default.fileExists(atPath: thumbnail.path) ? thumbnail : nil)
    }
}

/// Titles for File > Open Recent.
public enum RecentMenu {
    /// File names, with as many trailing folder names as it takes to tell apart files that share one,
    /// e.g. `Episode 1.mkv · Show A/Season 1`.
    public static func titles(for urls: [URL]) -> [String] {
        let names = urls.map(\.lastPathComponent)
        let folders = urls.map { Array($0.deletingLastPathComponent().pathComponents.dropFirst()) }
        var titles = names
        for name in Set(names) {
            let group = names.indices.filter { names[$0] == name }
            guard group.count > 1 else { continue }
            let deepest = group.map { folders[$0].count }.max() ?? 0
            var depth = 1
            while depth < deepest, Set(group.map { folders[$0].suffix(depth) }).count < group.count { depth += 1 }
            for i in group where !folders[i].isEmpty {
                titles[i] = "\(name) · \(folders[i].suffix(depth).joined(separator: "/"))"
            }
        }
        return titles
    }
}
