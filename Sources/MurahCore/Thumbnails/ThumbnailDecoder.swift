import CFFmpeg
import CoreGraphics
import Foundation

/// A small preview frame and the media time it was decoded at.
public struct Thumbnail: @unchecked Sendable {
    public let image: CGImage
    public let time: Double

    public init(image: CGImage, time: Double) {
        self.image = image
        self.time = time
    }
}

public struct ThumbnailError: Error, CustomStringConvertible, Sendable {
    public let description: String
}

/// Decodes the keyframe at or before a time into a small BGRA image. Opens the file lazily and
/// reuses its demuxer, decoder and scaler across calls, so hovering costs one keyframe decode.
public actor ThumbnailDecoder {
    private let url: URL
    private let width: Int
    private let ffmpeg = FFmpegState()

    /// Upper bound on packets read for one thumbnail, so a broken file cannot spin forever.
    private static let packetLimit = 4000
    // AVERROR_EOF and AVERROR(EAGAIN) are function-like macros, which Swift does not import.
    private static let errorEOF: Int32 = -0x2046_4F45
    private static let errorAgain: Int32 = -EAGAIN

    public init(url: URL, width: Int) {
        self.url = url
        self.width = width
    }

    public func thumbnail(at seconds: Double) throws -> Thumbnail {
        if ffmpeg.format == nil { try open() }
        guard let frame = ffmpeg.frame else { throw ThumbnailError(description: "Preview unavailable") }
        // Demuxers without an index (MPEG-TS) can land past the keyframe, so step back and retry.
        var time = seconds
        for backoff in [0.0, 2, 8, 30] {
            if backoff > 0 { av_frame_unref(frame) }
            let from = max(seconds - backoff, 0)
            time = try decodeKeyframe(from: from, upTo: backoff > 0 ? seconds : nil, fallback: seconds)
            if time <= seconds + 0.05 || from == 0 { break }
        }
        defer { av_frame_unref(frame) }
        return Thumbnail(image: try scale(frame), time: time)
    }

    /// Seeks to `seconds` and leaves a keyframe in `ffmpeg.frame`, returning its time: the first one,
    /// or with `limit` the last one not past it.
    private func decodeKeyframe(from seconds: Double, upTo limit: Double?, fallback: Double) throws -> Double {
        let streamIndex = ffmpeg.streamIndex
        guard let format = ffmpeg.format, let codec = ffmpeg.codec, let packet = ffmpeg.packet,
              let frame = ffmpeg.frame, let spare = ffmpeg.spare else {
            throw ThumbnailError(description: "Preview unavailable")
        }
        let stream = format.pointee.streams[Int(streamIndex)]!.pointee
        // Int64.min is AV_NOPTS_VALUE; transport streams often start well after zero.
        let start = stream.start_time == Int64.min ? 0 : stream.start_time
        guard let offset = Int64(exactly: (seconds / av_q2d(stream.time_base)).rounded(.down)) else {
            throw ThumbnailError(description: "No frame near \(Timeline.format(seconds))")
        }
        let target = start &+ offset
        try check(av_seek_frame(format, streamIndex, target, AVSEEK_FLAG_BACKWARD), "seek")
        avcodec_flush_buffers(codec)

        var best: Double?
        defer { av_frame_unref(spare) }
        func takeBest() -> Double? {
            guard let best else { return nil }
            av_frame_unref(frame)
            av_frame_move_ref(frame, spare)
            return best
        }

        var draining = false
        for _ in 0..<Self.packetLimit {
            let received = avcodec_receive_frame(codec, frame)
            if received == 0 {
                let pts = frame.pointee.best_effort_timestamp
                let time = pts == Int64.min ? fallback : Double(pts &- start) * av_q2d(stream.time_base)
                guard let limit else { return time }
                if time > limit + 0.05 { return takeBest() ?? time }
                av_frame_unref(spare)
                av_frame_move_ref(spare, frame)
                best = time
                continue
            }
            if received == Self.errorEOF { break }
            if received != Self.errorAgain { try check(received, "decode") }
            guard !draining else { break }
            if av_read_frame(format, packet) < 0 {
                draining = true
                avcodec_send_packet(codec, nil)
                continue
            }
            defer { av_packet_unref(packet) }
            guard packet.pointee.stream_index == streamIndex else { continue }
            try check(avcodec_send_packet(codec, packet), "decode")
        }
        if let time = takeBest() { return time }
        throw ThumbnailError(description: "No frame near \(Timeline.format(fallback))")
    }

    private func open() throws {
        var options: OpaquePointer?
        // Local files only: no network or concat protocols reachable from a crafted path.
        av_dict_set(&options, "protocol_whitelist", "file", 0)
        defer { av_dict_free(&options) }
        try check(avformat_open_input(&ffmpeg.format, "file:" + url.path, nil, &options), "open")
        let format = ffmpeg.format
        try check(avformat_find_stream_info(format, nil), "probe")

        var decoder: UnsafePointer<AVCodec>?
        let index = av_find_best_stream(format, AVMEDIA_TYPE_VIDEO, -1, -1, &decoder, 0)
        guard index >= 0, let decoder,
              let stream = format?.pointee.streams[Int(index)],
              stream.pointee.disposition & AV_DISPOSITION_ATTACHED_PIC == 0 else {
            throw ThumbnailError(description: "No video to preview")
        }
        ffmpeg.streamIndex = index
        ffmpeg.codec = avcodec_alloc_context3(decoder)
        guard let codec = ffmpeg.codec else { throw ThumbnailError(description: "Out of memory") }
        try check(avcodec_parameters_to_context(codec, stream.pointee.codecpar), "decoder setup")
        codec.pointee.thread_count = 1
        codec.pointee.skip_frame = AVDISCARD_NONKEY
        try check(avcodec_open2(codec, decoder, nil), "decoder open")

        ffmpeg.packet = av_packet_alloc()
        ffmpeg.frame = av_frame_alloc()
        ffmpeg.scaled = av_frame_alloc()
        ffmpeg.spare = av_frame_alloc()
        ffmpeg.scaler = sws_alloc_context()
        guard ffmpeg.packet != nil, ffmpeg.frame != nil, ffmpeg.scaled != nil, ffmpeg.spare != nil, let scaler = ffmpeg.scaler else { throw ThumbnailError(description: "Out of memory") }
        scaler.pointee.flags = SWS_AREA.rawValue
        scaler.pointee.threads = 1
    }

    private func scale(_ source: UnsafeMutablePointer<AVFrame>) throws -> CGImage {
        guard let scaled = ffmpeg.scaled, let scaler = ffmpeg.scaler, source.pointee.width > 0, source.pointee.height > 0 else {
            throw ThumbnailError(description: "Preview unavailable")
        }
        let aspect = source.pointee.sample_aspect_ratio
        let pixelAspect = aspect.num > 0 && aspect.den > 0 ? av_q2d(aspect) : 1
        let displayWidth = Double(source.pointee.width) * pixelAspect
        // A crafted pixel aspect must not ask for a huge image.
        let height = Int(min(max(2, (Double(width) * Double(source.pointee.height) / displayWidth).rounded()), Double(width * 4)))

        av_frame_unref(scaled)
        scaled.pointee.width = Int32(width)
        scaled.pointee.height = Int32(height)
        scaled.pointee.format = AV_PIX_FMT_BGRA.rawValue
        try check(sws_scale_frame(scaler, scaled, source), "scale")

        let stride = Int(scaled.pointee.linesize.0)
        let bytes = Data(bytes: scaled.pointee.data.0!, count: stride * height)
        guard let provider = CGDataProvider(data: bytes as CFData),
              let image = CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: stride,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else {
            throw ThumbnailError(description: "Preview unavailable")
        }
        return image
    }

    private func check(_ code: Int32, _ step: String) throws {
        guard code < 0 else { return }
        var buffer = [CChar](repeating: 0, count: 128)
        av_strerror(code, &buffer, buffer.count)
        let reason = buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
        throw ThumbnailError(description: "Preview \(step) failed: \(reason)")
    }
}

/// Owns the FFmpeg contexts so they are freed with the decoder; an actor deinit cannot touch them.
private final class FFmpegState {
    var format: UnsafeMutablePointer<AVFormatContext>?
    var codec: UnsafeMutablePointer<AVCodecContext>?
    var scaler: UnsafeMutablePointer<SwsContext>?
    var packet: UnsafeMutablePointer<AVPacket>?
    var frame: UnsafeMutablePointer<AVFrame>?
    var scaled: UnsafeMutablePointer<AVFrame>?
    var spare: UnsafeMutablePointer<AVFrame>?
    var streamIndex: Int32 = -1

    deinit {
        av_frame_free(&spare)
        av_frame_free(&scaled)
        av_frame_free(&frame)
        av_packet_free(&packet)
        sws_free_context(&scaler)
        avcodec_free_context(&codec)
        avformat_close_input(&format)
    }
}
