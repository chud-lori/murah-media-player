import Foundation

/// Season and episode numbers read from a file name such as `Show.S01E02.mkv` or `Show 1x02.mkv`.
public struct EpisodeNumber: Equatable, Comparable, Sendable {
    public var season: Int?
    public var episode: Int

    public init(season: Int?, episode: Int) {
        self.season = season
        self.episode = episode
    }

    public static func < (a: EpisodeNumber, b: EpisodeNumber) -> Bool {
        (a.season ?? 0, a.episode) < (b.season ?? 0, b.episode)
    }

    nonisolated(unsafe) private static let patterns: [(Regex<(Substring, Substring, Substring)>, hasSeason: Bool)] = [
        (/(?i)s(\d{1,2})[ ._-]?e(\d{1,3})/, true),
        // Word boundaries keep resolutions like 1920x1080 from matching.
        (/(?i)\b(\d{1,2})x(\d{2,3})\b/, true),
        (/(?i)\b(e|ep|episode)[ ._-]?(\d{1,3})\b/, false),
    ]

    public init?(fileName: String) {
        let name = (fileName as NSString).deletingPathExtension
        for (pattern, hasSeason) in Self.patterns {
            guard let match = name.firstMatch(of: pattern) else { continue }
            if hasSeason {
                guard let season = Int(match.1), let episode = Int(match.2) else { continue }
                self.init(season: season, episode: episode)
            } else {
                guard let episode = Int(match.2) else { continue }
                self.init(season: nil, episode: episode)
            }
            return
        }
        return nil
    }
}

public enum Episodes {
    /// Numbered episodes first in episode order, then the other files in Finder's natural order (`E2` before `E10`).
    public static func precedes(_ a: URL, _ b: URL) -> Bool {
        let nameA = a.lastPathComponent, nameB = b.lastPathComponent
        switch (EpisodeNumber(fileName: nameA), EpisodeNumber(fileName: nameB)) {
        case let (ea?, eb?) where ea != eb: return ea < eb
        case (.some, nil): return true
        case (nil, .some): return false
        default: return nameA.localizedStandardCompare(nameB) == .orderedAscending
        }
    }

    public static func sorted(_ urls: [URL]) -> [URL] {
        urls.sorted(by: precedes)
    }

    /// The file that follows `current` among `siblings`, or nil when it is the last one.
    public static func next(after current: URL, in siblings: [URL]) -> URL? {
        let others = siblings.filter { $0.standardizedFileURL != current.standardizedFileURL }
        return sorted(others).first { precedes(current, $0) }
    }
}
