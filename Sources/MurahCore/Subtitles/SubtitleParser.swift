import Foundation

/// One timed subtitle line; times are seconds from the start of the file.
public struct SubtitleCue: Sendable, Equatable {
    public let start: Double
    public let end: Double
    public let text: String

    public init(start: Double, end: Double, text: String) {
        self.start = start
        self.end = end
        self.text = text
    }
}

public enum SubtitleParser {
    /// Real subtitle files stay under a few hundred kilobytes.
    static let maxFileSize = 20_000_000
    /// No film runs 100 hours; longer times are damage or a crafted file.
    static let maxTime = 100.0 * 3600
    /// Parses SRT or ASS/SSA by extension. Files that are not UTF-8 are read as Windows-1252.
    public static func parse(_ url: URL) throws -> [SubtitleCue] {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= maxFileSize else { throw SubtitleSyncError.fileTooLarge }
        let data = try Data(contentsOf: url)
        let source = String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .windowsCP1252)
            ?? String(decoding: data, as: UTF8.self)
        switch url.pathExtension.lowercased() {
        case "ass", "ssa": return parseASS(source)
        default: return parseSRT(source)
        }
    }

    public static func parseSRT(_ source: String) -> [SubtitleCue] {
        var cues: [SubtitleCue] = []
        let lines = normalized(source).components(separatedBy: "\n")
        var i = 0
        while i < lines.count {
            guard let arrow = lines[i].range(of: "-->") else { i += 1; continue }
            let startText = lines[i][..<arrow.lowerBound]
            // Some files append position hints after the end time, e.g. "X1:100".
            let endText = lines[i][arrow.upperBound...].split(separator: " ", omittingEmptySubsequences: true).first ?? ""
            i += 1
            var body: [String] = []
            while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).isEmpty {
                body.append(lines[i])
                i += 1
            }
            guard let start = seconds(startText), let end = seconds(endText), end > start else { continue }
            cues.append(SubtitleCue(start: start, end: end, text: stripTags(body.joined(separator: "\n"))))
        }
        return cues.sorted { $0.start < $1.start }
    }

    public static func parseASS(_ source: String) -> [SubtitleCue] {
        var cues: [SubtitleCue] = []
        var inEvents = false
        var fields = ["layer", "start", "end", "style", "name", "marginl", "marginr", "marginv", "effect", "text"]
        for raw in normalized(source).components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                inEvents = line.lowercased() == "[events]"
                continue
            }
            guard inEvents, let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].lowercased()
            let value = line[line.index(after: colon)...]
            if key == "format" {
                fields = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
                continue
            }
            guard key == "dialogue", let startIndex = fields.firstIndex(of: "start"),
                  let endIndex = fields.firstIndex(of: "end"), let textIndex = fields.firstIndex(of: "text") else { continue }
            // Text is the last field and may itself contain commas.
            let parts = value.split(separator: ",", maxSplits: fields.count - 1, omittingEmptySubsequences: false)
            guard parts.count == fields.count, let start = seconds(parts[startIndex]),
                  let end = seconds(parts[endIndex]), end > start else { continue }
            let text = parts[textIndex]
                .replacingOccurrences(of: "\\N", with: "\n")
                .replacingOccurrences(of: "\\n", with: "\n")
                .replacingOccurrences(of: "\\h", with: " ")
                .replacingOccurrences(of: #"\{[^}]*\}"#, with: "", options: .regularExpression)
            cues.append(SubtitleCue(start: start, end: end, text: text))
        }
        return cues.sorted { $0.start < $1.start }
    }

    /// Accepts "01:02:03,450", "1:02:03.45" (ASS centiseconds) and "02:03.450".
    static func seconds<S: StringProtocol>(_ text: S) -> Double? {
        let parts = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".").split(separator: ":")
        guard (2...3).contains(parts.count) else { return nil }
        var total = 0.0
        for part in parts {
            guard let value = Double(part), value.isFinite, value >= 0 else { return nil }
            total = total * 60 + value
        }
        return total < maxTime ? total : nil
    }

    private static func normalized(_ source: String) -> String {
        var text = source.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        return text
    }

    private static func stripTags(_ text: String) -> String {
        text.replacingOccurrences(of: #"<[^>]+>|\{\\[^}]*\}"#, with: "", options: .regularExpression)
    }
}
