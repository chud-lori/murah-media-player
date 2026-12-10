import Foundation

/// When a saved position is worth resuming from.
public enum ResumePolicy {
    public static let leadingFraction = 0.03
    public static let trailingFraction = 0.05

    /// Nil in the first or last few percent: the viewer barely started or already reached the credits.
    public static func start(position: Double, duration: Double) -> Double? {
        guard duration > 0, position.isFinite else { return nil }
        let fraction = position / duration
        guard fraction >= leadingFraction, fraction <= 1 - trailingFraction else { return nil }
        return position
    }
}

/// Resume positions, bookmarks and per-show memory on top of a `LibraryStore`.
public final class Library {
    public private(set) var data: LibraryData
    public let store: LibraryStore
    /// Set when the store file was unreadable and moved aside on load.
    public let setAside: URL?

    /// Oldest unbookmarked records beyond this are dropped to keep the file small.
    static let maxFiles = 1000

    public init(store: LibraryStore) throws {
        self.store = store
        let loaded = try store.load()
        data = loaded.data
        setAside = loaded.setAside
    }

    public func save() throws {
        try store.save(data)
    }

    // MARK: Files

    public func record(for identity: FileIdentity) -> FileRecord? {
        index(for: identity).map { data.files[$0] }
    }

    public func resumeStart(for identity: FileIdentity) -> Double? {
        guard let record = record(for: identity), !record.finished else { return nil }
        return ResumePolicy.start(position: record.position, duration: record.duration)
    }

    public func recordProgress(_ identity: FileIdentity, position: Double, duration: Double, now: Date = Date()) {
        update(identity, now: now) { record in
            record.position = position
            if duration > 0 { record.duration = duration }
            record.finished = record.duration > 0 && position / record.duration > 1 - ResumePolicy.trailingFraction
        }
    }

    /// Puts a file at the top of the recent list as soon as it opens, keeping any saved position.
    public func recordOpen(_ identity: FileIdentity, now: Date = Date()) {
        update(identity, now: now) { _ in }
    }

    /// Unfinished files that still exist, most recent first.
    public func continueWatching(limit: Int = 8) -> [FileRecord] {
        latestExisting(limit: limit) { !$0.finished && ResumePolicy.start(position: $0.position, duration: $0.duration) != nil }
    }

    /// Files played since the recent list was last cleared, finished or not, most recent first.
    public func recentlyPlayed(limit: Int = 10) -> [FileRecord] {
        let cleared = data.recentClearedAt ?? .distantPast
        return latestExisting(limit: limit) { $0.lastPlayed > cleared }
    }

    /// Empties the recent list without forgetting resume positions, bookmarks or show memory.
    public func clearRecent(now: Date = Date()) {
        data.recentClearedAt = now
    }

    // MARK: Bookmarks

    public func bookmarks(for identity: FileIdentity) -> [Bookmark] {
        record(for: identity)?.bookmarks ?? []
    }

    @discardableResult
    public func addBookmark(_ identity: FileIdentity, at time: Double, name: String, now: Date = Date()) -> Bookmark {
        let bookmark = Bookmark(time: time, name: name)
        update(identity, now: now) { record in
            record.bookmarks.append(bookmark)
            record.bookmarks.sort { $0.time < $1.time }
        }
        return bookmark
    }

    public func renameBookmark(_ identity: FileIdentity, id: UUID, to name: String) {
        guard let i = index(for: identity), let b = data.files[i].bookmarks.firstIndex(where: { $0.id == id }) else { return }
        data.files[i].bookmarks[b].name = name
    }

    public func deleteBookmark(_ identity: FileIdentity, id: UUID) {
        guard let i = index(for: identity) else { return }
        data.files[i].bookmarks.removeAll { $0.id == id }
    }

    /// Small tolerances let repeated presses walk past a bookmark the playhead is sitting on.
    public static func bookmark(after position: Double, in bookmarks: [Bookmark]) -> Bookmark? {
        bookmarks.first { $0.time > position + 0.5 }
    }

    public static func bookmark(before position: Double, in bookmarks: [Bookmark]) -> Bookmark? {
        bookmarks.last { $0.time < position - 1.5 }
    }

    // MARK: Shows

    public func show(for identity: FileIdentity) -> ShowMemory {
        data.shows[identity.folder] ?? ShowMemory()
    }

    public func updateShow(for identity: FileIdentity, _ change: (inout ShowMemory) -> Void) {
        change(&data.shows[identity.folder, default: ShowMemory()])
    }

    // MARK: Private

    /// One record per path, newest first; only as many files are checked on disk as the list shows.
    private func latestExisting(limit: Int, where include: (FileRecord) -> Bool) -> [FileRecord] {
        var seen: Set<String> = []
        var result: [FileRecord] = []
        for record in data.files.filter(include).sorted(by: { $0.lastPlayed > $1.lastPlayed }) where result.count < limit {
            guard seen.insert(record.identity.path).inserted, FileManager.default.fileExists(atPath: record.identity.path) else { continue }
            result.append(record)
        }
        return result
    }

    /// Exact match first; otherwise the same content whose old path is gone, i.e. a rename or move.
    private func index(for identity: FileIdentity) -> Int? {
        if let i = data.files.firstIndex(where: { $0.identity == identity }) { return i }
        guard let i = data.files.firstIndex(where: {
            $0.identity.sameContent(as: identity) && !FileManager.default.fileExists(atPath: $0.identity.path)
        }) else { return nil }
        data.files[i].identity = identity
        return i
    }

    private func update(_ identity: FileIdentity, now: Date, _ change: (inout FileRecord) -> Void) {
        let i: Int
        if let existing = index(for: identity) {
            i = existing
        } else {
            // A different file now sits at this path; its old record no longer applies.
            data.files.removeAll { $0.identity.path == identity.path }
            data.files.append(FileRecord(identity: identity, lastPlayed: now))
            i = data.files.count - 1
        }
        data.files[i].lastPlayed = now
        change(&data.files[i])
        prune()
    }

    private func prune() {
        guard data.files.count > Self.maxFiles else { return }
        let removable = data.files.indices
            .filter { data.files[$0].bookmarks.isEmpty }
            .sorted { data.files[$0].lastPlayed < data.files[$1].lastPlayed }
            .prefix(data.files.count - Self.maxFiles)
        for i in removable.sorted(by: >) { data.files.remove(at: i) }
    }
}
