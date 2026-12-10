import Foundation

/// One row of a track picker. `id` nil is the "Off" row, which sets `sid`/`aid` to "no".
public struct TrackChoice: Sendable, Equatable {
    public let id: Int?
    public let title: String
    public let isSelected: Bool

    public init(id: Int?, title: String, isSelected: Bool) {
        self.id = id
        self.title = title
        self.isSelected = isSelected
    }

    /// "Off" first, then tracks of `kind`; external files show their file name, since mpv titles them "srt".
    public static func choices(from tracks: [MPVTrack], kind: MPVTrack.Kind) -> [TrackChoice] {
        let matching = tracks.filter { $0.kind == kind }
        let off = TrackChoice(id: nil, title: "Off", isSelected: !matching.contains(where: \.isSelected))
        return [off] + matching.map { track in
            var title = track.displayName
            if track.isExternal, let file = track.externalFilename {
                title = URL(fileURLWithPath: file).lastPathComponent
            }
            if let channels = track.channelCount, kind == .audio, channels > 2 {
                title += ", \(channels) ch"
            }
            return TrackChoice(id: track.id, title: title, isSelected: track.isSelected)
        }
    }

    /// Value for the `sid`/`aid` property.
    public var propertyValue: String { id.map(String.init) ?? "no" }
}
