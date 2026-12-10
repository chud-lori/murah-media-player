import CryptoKit
import Foundation

/// Path plus a cheap content fingerprint, so a renamed or moved file keeps its progress.
public struct FileIdentity: Codable, Hashable, Sendable {
    public var path: String
    public var size: Int64
    /// SHA-256 of the first and last `sampleSize` bytes; the whole file is never read.
    public var partialHash: String

    static let sampleSize = 64 * 1024

    public init(path: String, size: Int64, partialHash: String) {
        self.path = path
        self.size = size
        self.partialHash = partialHash
    }

    public init(of url: URL) throws {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        var hasher = SHA256()
        try handle.seek(toOffset: 0)
        hasher.update(data: try handle.read(upToCount: Self.sampleSize) ?? Data())
        if size > UInt64(Self.sampleSize) {
            try handle.seek(toOffset: size - UInt64(Self.sampleSize))
            hasher.update(data: try handle.read(upToCount: Self.sampleSize) ?? Data())
        }
        self.init(
            path: url.standardizedFileURL.path,
            size: Int64(size),
            partialHash: hasher.finalize().map { String(format: "%02x", $0) }.joined())
    }

    public func sameContent(as other: FileIdentity) -> Bool {
        size == other.size && partialHash == other.partialHash
    }

    /// Per-show memory is keyed by this folder.
    public var folder: String { (path as NSString).deletingLastPathComponent }
}
