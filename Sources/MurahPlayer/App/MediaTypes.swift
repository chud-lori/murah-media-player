import UniformTypeIdentifiers

enum MediaTypes {
    /// Extensions with no system UTType (mkv on some systems) are matched through `filenameExtension`.
    static let videoExtensions = ["mkv", "mp4", "m4v", "mov", "avi", "webm", "wmv", "flv", "ts", "m2ts", "mpg", "mpeg", "ogv", "3gp"]
    static let audioExtensions = ["mp3", "m4a", "aac", "flac", "wav", "ogg", "opus", "ac3", "eac3", "dts", "mka"]

    static let openable: [UTType] = [.movie, .audiovisualContent, .audio]
        + (videoExtensions + audioExtensions).compactMap { UTType(filenameExtension: $0) }

    static func isPlayable(_ url: URL) -> Bool {
        (videoExtensions + audioExtensions).contains(url.pathExtension.lowercased())
    }
}
