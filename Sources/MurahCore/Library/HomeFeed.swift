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
