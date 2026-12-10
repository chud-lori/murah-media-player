import Foundation

/// Everything the library remembers, saved as one JSON file.
public struct LibraryData: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion = LibraryData.currentSchemaVersion
    public var files: [FileRecord] = []
    /// Keyed by the folder that holds the episodes.
    public var shows: [String: ShowMemory] = [:]
    /// Files last played at or before this time are left out of the recent list.
    public var recentClearedAt: Date?

    public init() {}

    /// Missing keys fall back to defaults, so adding a field never needs a schema bump.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decode(Int.self, forKey: .schemaVersion)
        files = try c.decodeIfPresent([FileRecord].self, forKey: .files) ?? []
        shows = try c.decodeIfPresent([String: ShowMemory].self, forKey: .shows) ?? [:]
        recentClearedAt = try c.decodeIfPresent(Date.self, forKey: .recentClearedAt)
    }
}

public struct FileRecord: Codable, Equatable, Sendable {
    public var identity: FileIdentity
    public var position: Double = 0
    public var duration: Double = 0
    public var lastPlayed: Date
    public var finished = false
    /// Kept sorted by time.
    public var bookmarks: [Bookmark] = []

    public init(identity: FileIdentity, lastPlayed: Date) {
        self.identity = identity
        self.lastPlayed = lastPlayed
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        identity = try c.decode(FileIdentity.self, forKey: .identity)
        position = try c.decodeIfPresent(Double.self, forKey: .position) ?? 0
        duration = try c.decodeIfPresent(Double.self, forKey: .duration) ?? 0
        lastPlayed = try c.decode(Date.self, forKey: .lastPlayed)
        finished = try c.decodeIfPresent(Bool.self, forKey: .finished) ?? false
        bookmarks = try c.decodeIfPresent([Bookmark].self, forKey: .bookmarks) ?? []
    }
}

public struct Bookmark: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var time: Double
    public var name: String

    public init(id: UUID = UUID(), time: Double, name: String) {
        self.id = id
        self.time = time
        self.name = name
    }
}

public struct TimeRange: Codable, Equatable, Sendable {
    public var start: Double
    public var end: Double

    public init(start: Double, end: Double) {
        self.start = start
        self.end = end
    }
}

/// Choices that carry over to every file in the same folder.
public struct ShowMemory: Codable, Equatable, Sendable {
    public var subtitleLanguage: String?
    public var audioLanguage: String?
    public var subtitleDelay: Double?
    public var intro: TimeRange?
    public var autoSkip = false

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        subtitleLanguage = try c.decodeIfPresent(String.self, forKey: .subtitleLanguage)
        audioLanguage = try c.decodeIfPresent(String.self, forKey: .audioLanguage)
        subtitleDelay = try c.decodeIfPresent(Double.self, forKey: .subtitleDelay)
        intro = try c.decodeIfPresent(TimeRange.self, forKey: .intro)
        autoSkip = try c.decodeIfPresent(Bool.self, forKey: .autoSkip) ?? false
    }
}

/// Reads and writes `library.json` in one directory. Writes are atomic; a file that cannot be
/// read is renamed aside, never overwritten.
public struct LibraryStore: Sendable {
    public let directory: URL
    public var fileURL: URL { directory.appendingPathComponent("library.json") }

    public init(directory: URL) {
        self.directory = directory
    }

    /// `~/Library/Application Support/Murah Player`.
    public static func standard() throws -> LibraryStore {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return LibraryStore(directory: support.appendingPathComponent("Murah Player", isDirectory: true))
    }

    public struct Loaded: Sendable {
        public var data: LibraryData
        /// Where an unreadable or newer-schema file was moved, if that happened.
        public var setAside: URL?
    }

    public func load() throws -> Loaded {
        let raw: Data
        do {
            raw = try Data(contentsOf: fileURL)
        } catch CocoaError.fileReadNoSuchFile {
            return Loaded(data: LibraryData())
        }
        let decoder = JSONDecoder()
        guard let version = try? decoder.decode(VersionProbe.self, from: raw).schemaVersion else {
            return Loaded(data: LibraryData(), setAside: try setAside("corrupt"))
        }
        guard version <= LibraryData.currentSchemaVersion else {
            return Loaded(data: LibraryData(), setAside: try setAside("v\(version)"))
        }
        guard var data = try? decoder.decode(LibraryData.self, from: raw) else {
            return Loaded(data: LibraryData(), setAside: try setAside("corrupt"))
        }
        data.schemaVersion = LibraryData.currentSchemaVersion
        return Loaded(data: data)
    }

    public func save(_ data: LibraryData) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(data).write(to: fileURL, options: .atomic)
    }

    private struct VersionProbe: Decodable { let schemaVersion: Int }

    private func setAside(_ reason: String) throws -> URL {
        let stamp = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withFullDate, .withTime])
        let target = directory.appendingPathComponent("library.\(reason)-\(stamp)-\(UUID().uuidString.prefix(8)).json")
        try FileManager.default.moveItem(at: fileURL, to: target)
        return target
    }
}
