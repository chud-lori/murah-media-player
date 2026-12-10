import Observation

/// Seek-bar preview source: caches thumbnails per time bucket and keeps at most one decode in
/// flight. Requests made while a decode runs collapse to the latest one.
@MainActor
@Observable
public final class ThumbnailProvider {
    /// The thumbnail for the most recently requested bucket, or the last one shown until it arrives.
    public private(set) var current: Thumbnail?
    /// Set when decoding fails; later requests are ignored so a broken file is not retried.
    public private(set) var failure: String?

    @ObservationIgnored private let interval: Double
    @ObservationIgnored private let capacity: Int
    @ObservationIgnored private let decode: @Sendable (Double) async throws -> Thumbnail
    @ObservationIgnored private var cache: [Int: Thumbnail] = [:]
    @ObservationIgnored private var recent: [Int] = []
    @ObservationIgnored private var wanted: Int?
    @ObservationIgnored private var pending: Int?
    @ObservationIgnored private var isDecoding = false

    /// `interval` is the bucket length in seconds; `capacity` bounds the cache in thumbnails.
    public init(interval: Double, capacity: Int, decode: @escaping @Sendable (Double) async throws -> Thumbnail) {
        self.interval = max(interval, 0.1)
        self.capacity = max(capacity, 1)
        self.decode = decode
    }

    public convenience init(decoder: ThumbnailDecoder, duration: Double, capacity: Int = 60) {
        self.init(interval: max(1, duration / 200), capacity: capacity) { try await decoder.thumbnail(at: $0) }
    }

    public func request(_ seconds: Double) {
        let key = Int(max(seconds, 0) / interval)
        wanted = key
        if let hit = cache[key] {
            remember(key, hit)
            current = hit
            return
        }
        guard failure == nil else { return }
        pending = key
        guard !isDecoding else { return }
        isDecoding = true
        Task { await drain() }
    }

    private func drain() async {
        while let key = pending {
            pending = nil
            do {
                let thumbnail = try await decode((Double(key) + 0.5) * interval)
                remember(key, thumbnail)
                if wanted == key { current = thumbnail }
            } catch {
                failure = "\(error)"
                pending = nil
            }
        }
        isDecoding = false
    }

    private func remember(_ key: Int, _ thumbnail: Thumbnail) {
        cache[key] = thumbnail
        recent.removeAll { $0 == key }
        recent.append(key)
        if recent.count > capacity { cache[recent.removeFirst()] = nil }
    }
}
