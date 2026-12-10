import Foundation

/// One entry of mpv's `chapter-list` property.
public struct Chapter: Equatable, Sendable {
    public var title: String
    public var time: Double

    public init(title: String, time: Double) {
        self.title = title
        self.time = time
    }

    public static func list(from node: MPVNode) -> [Chapter] {
        (node.array ?? []).compactMap { item in
            guard let time = item["time"]?.double else { return nil }
            return Chapter(title: item["title"]?.string ?? "", time: time)
        }
    }
}

/// A stretch of the timeline the viewer can skip.
public struct SkipRange: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case intro, credits }

    public var kind: Kind
    public var range: TimeRange

    public init(kind: Kind, range: TimeRange) {
        self.kind = kind
        self.range = range
    }

    /// Stops offering the skip in the last half second, where it would do nothing useful.
    public func contains(_ position: Double) -> Bool {
        position >= range.start && position < range.end - 0.5
    }

    static let introWords: Set<String> = ["intro", "opening", "op"]
    static let creditsWords: Set<String> = ["credits", "ed", "ending", "outro"]

    /// Kind of a chapter title, by whole words: "OP" matches, "Operation" does not. Intro wins
    /// on "Opening credits".
    public static func kind(ofChapterTitle title: String) -> Kind? {
        let words = Set(title.lowercased().split { !$0.isLetter }.map(String.init))
        if !words.isDisjoint(with: introWords) { return .intro }
        if !words.isDisjoint(with: creditsWords) { return .credits }
        return nil
    }

    /// Ranges from named chapters; each runs to the next chapter or the end of the file.
    public static func fromChapters(_ chapters: [Chapter], duration: Double) -> [SkipRange] {
        let sorted = chapters.sorted { $0.time < $1.time }
        return sorted.enumerated().compactMap { index, chapter in
            guard let kind = kind(ofChapterTitle: chapter.title) else { return nil }
            let end = index + 1 < sorted.count ? sorted[index + 1].time : duration
            guard end > chapter.time else { return nil }
            return SkipRange(kind: kind, range: TimeRange(start: chapter.time, end: end))
        }
    }

    /// Chapter names win; the intro marked once for the show is the fallback.
    public static func resolve(chapters: [Chapter], duration: Double, markedIntro: TimeRange?) -> [SkipRange] {
        var ranges = fromChapters(chapters, duration: duration)
        if !ranges.contains(where: { $0.kind == .intro }), let markedIntro, markedIntro.end > markedIntro.start {
            ranges.insert(SkipRange(kind: .intro, range: markedIntro), at: 0)
        }
        return ranges
    }
}
