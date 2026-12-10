import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Home screen thumbnails as small JPEGs in a directory of their own, never next to the videos.
public actor ThumbnailCache {
    public nonisolated let directory: URL
    private let render: @Sendable (URL, Double) async throws -> Data

    static let capacity = 200
    static let width = 320
    /// A thumbnail is kept until the resume position moves further than this from where it was taken.
    static let staleAfter = 30.0
    private static let positionAttribute = "com.chudlori.murahplayer.position"

    public init(directory: URL) {
        self.init(directory: directory, render: Self.renderJPEG)
    }

    /// `render` returns JPEG data for a video at a time; tests replace the decoder with it.
    init(directory: URL, render: @escaping @Sendable (URL, Double) async throws -> Data) {
        self.directory = directory
        self.render = render
    }

    public nonisolated func fileURL(for key: String) -> URL {
        let hash = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent("\(hash).jpg")
    }

    /// Writes a thumbnail for `key` unless the cached one was taken near `position`. True when it wrote one.
    func update(key: String, video: URL, position: Double) async throws -> Bool {
        let file = fileURL(for: key)
        guard Self.needsImage(takenAt: Self.takenAt(file), position: position) else { return false }
        let jpeg = try await render(video, position)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try jpeg.write(to: file, options: .atomic)
        try Self.setTakenAt(position, on: file)
        try evict()
        return true
    }

    static func needsImage(takenAt: Double?, position: Double) -> Bool {
        guard let takenAt else { return true }
        return abs(position - takenAt) > staleAfter
    }

    /// Deletes the oldest thumbnails beyond `capacity`.
    private func evict() throws {
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])
            .filter { $0.pathExtension == "jpg" }
        guard files.count > Self.capacity else { return }
        let dated = try files.map { ($0, try $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate ?? .distantPast) }
        for (file, _) in dated.sorted(by: { $0.1 < $1.1 }).prefix(files.count - Self.capacity) {
            try FileManager.default.removeItem(at: file)
        }
    }

    /// The position is kept in an extended attribute, so it lives and dies with the image file.
    private static func takenAt(_ file: URL) -> Double? {
        var position = 0.0
        let size = withUnsafeMutableBytes(of: &position) {
            getxattr(file.path, positionAttribute, $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW)
        }
        return size == MemoryLayout<Double>.size && position.isFinite ? position : nil
    }

    private static func setTakenAt(_ position: Double, on file: URL) throws {
        var position = position
        let result = withUnsafeBytes(of: &position) {
            setxattr(file.path, positionAttribute, $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW)
        }
        guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    private static func renderJPEG(video: URL, position: Double) async throws -> Data {
        let thumbnail = try await ThumbnailDecoder(url: video, width: width).thumbnail(at: position)
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw ThumbnailError(description: "JPEG encoder unavailable")
        }
        CGImageDestinationAddImage(destination, thumbnail.image, [kCGImageDestinationLossyCompressionQuality: 0.75] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw ThumbnailError(description: "Could not encode the thumbnail") }
        return data as Data
    }
}
