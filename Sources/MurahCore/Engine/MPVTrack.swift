/// One entry of mpv's `track-list` property.
public struct MPVTrack: Sendable, Equatable, Identifiable {
    public enum Kind: String, Sendable { case video, audio, sub }

    public let id: Int
    public let kind: Kind
    public let title: String?
    public let lang: String?
    public let codec: String?
    public let isExternal: Bool
    public let externalFilename: String?
    public let isSelected: Bool
    public let isDefault: Bool
    public let channelCount: Int?

    public init?(node: MPVNode) {
        guard let id = node["id"]?.int,
              let kind = node["type"]?.string.flatMap(Kind.init(rawValue:)) else { return nil }
        self.id = Int(id)
        self.kind = kind
        title = node["title"]?.string
        lang = node["lang"]?.string
        codec = node["codec"]?.string
        isExternal = node["external"]?.bool ?? false
        externalFilename = node["external-filename"]?.string
        isSelected = node["selected"]?.bool ?? false
        isDefault = node["default"]?.bool ?? false
        channelCount = node["demux-channel-count"]?.int.map(Int.init)
    }

    /// Menu label such as "English (ass)" or "Track 2".
    public var displayName: String {
        let base = title ?? lang ?? "Track \(id)"
        if let codec { return "\(base) (\(codec))" }
        return base
    }
}
