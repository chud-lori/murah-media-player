import Accelerate
import CFFmpeg
import Foundation

public struct AudioDecodeError: Error, CustomStringConvertible, Sendable {
    public let description: String

    init(_ message: String) { description = message }

    init(_ context: String, code: Int32) {
        var buffer = [CChar](repeating: 0, count: 128)
        av_strerror(code, &buffer, buffer.count)
        description = "\(context): \(String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self))"
    }

    static func check(_ code: Int32, _ context: @autoclosure () -> String) throws {
        if code < 0 { throw AudioDecodeError(context(), code: code) }
    }
}

/// Decodes one audio stream to 16 kHz mono and keeps only the RMS level of each 10 ms frame,
/// so a two hour film costs a few megabytes instead of the decoded samples.
public enum AudioLevels {
    public static let sampleRate: Int32 = 16_000
    public static let frameDuration = 0.01
    static let samplesPerFrame = 160

    /// `streamIndex` is FFmpeg's stream index (mpv's `ff-index`); nil picks the default audio stream.
    /// Frame 0 is the file's start time, which is where mpv's timeline and subtitle times begin.
    public static func decode(_ url: URL, streamIndex: Int? = nil,
                              progress: (@Sendable (Double) -> Void)? = nil) throws -> [Float] {
        var format: UnsafeMutablePointer<AVFormatContext>?
        var options: OpaquePointer?
        // Local files only: no network or concat protocols reachable from a crafted path.
        av_dict_set(&options, "protocol_whitelist", "file", 0)
        defer { av_dict_free(&options) }
        try AudioDecodeError.check(avformat_open_input(&format, "file:" + url.path, nil, &options), "Cannot open \(url.lastPathComponent)")
        defer { avformat_close_input(&format) }
        try AudioDecodeError.check(avformat_find_stream_info(format, nil), "Cannot read \(url.lastPathComponent)")
        guard let format else { throw AudioDecodeError("Cannot open \(url.lastPathComponent)") }

        let index = av_find_best_stream(format, AVMEDIA_TYPE_AUDIO, Int32(streamIndex ?? -1), -1, nil, 0)
        guard index >= 0, let stream = format.pointee.streams[Int(index)] else { throw AudioDecodeError("No audio track to sync with") }
        for i in 0..<Int(format.pointee.nb_streams) where i != Int(index) {
            format.pointee.streams[i]?.pointee.discard = AVDISCARD_ALL
        }

        guard let codec = avcodec_find_decoder(stream.pointee.codecpar.pointee.codec_id) else {
            throw AudioDecodeError("No decoder for this audio format")
        }
        var decoder = avcodec_alloc_context3(codec)
        defer { avcodec_free_context(&decoder) }
        try AudioDecodeError.check(avcodec_parameters_to_context(decoder, stream.pointee.codecpar), "Audio decoder setup")
        try AudioDecodeError.check(avcodec_open2(decoder, codec, nil), "Audio decoder setup")

        var packet = av_packet_alloc()
        defer { av_packet_free(&packet) }
        var frame = av_frame_alloc()
        defer { av_frame_free(&frame) }
        var resampler: OpaquePointer?
        defer { swr_free(&resampler) }
        var resamplerInput: (format: Int32, rate: Int32, channels: Int32)?

        let timeBase = av_q2d(stream.pointee.time_base)
        let fileStart = format.pointee.start_time == Int64.min ? 0 : Double(format.pointee.start_time) / Double(AV_TIME_BASE)
        let duration = format.pointee.duration > 0 ? Double(format.pointee.duration) / Double(AV_TIME_BASE) : 0
        var meter = LevelMeter()
        var origin: Double?
        var lastReported = 0.0
        var scratch = [Float](repeating: 0, count: 4096)

        func convert(_ input: UnsafeMutablePointer<AVFrame>?) throws {
            let inCount = input?.pointee.nb_samples ?? 0
            let capacity = Int(swr_get_out_samples(resampler, inCount)) + 32
            if scratch.count < capacity { scratch = [Float](repeating: 0, count: capacity) }
            let produced = scratch.withUnsafeMutableBytes { out -> Int32 in
                var outPlane: UnsafeMutablePointer<UInt8>? = out.baseAddress?.assumingMemoryBound(to: UInt8.self)
                let inPlanes = UnsafeRawPointer(input?.pointee.extended_data)?.assumingMemoryBound(to: UnsafePointer<UInt8>?.self)
                return swr_convert(resampler, &outPlane, Int32(capacity), inPlanes, inCount)
            }
            try AudioDecodeError.check(produced, "Audio resampling")
            scratch.withUnsafeBufferPointer { meter.add(UnsafeBufferPointer(rebasing: $0[..<Int(produced)])) }
        }

        func drainDecoder() throws {
            while true {
                let status = avcodec_receive_frame(decoder, frame)
                if status == -EAGAIN || status == averrorEOF { return }
                try AudioDecodeError.check(status, "Audio decoding")
                defer { av_frame_unref(frame) }
                guard let frame else { return }
                let input = (format: frame.pointee.format, rate: frame.pointee.sample_rate, channels: frame.pointee.ch_layout.nb_channels)
                // Streams can switch layout or rate mid-way (5.1 to 2.0 at an ad break), so rebuild on a change.
                if resamplerInput.map({ $0 != input }) ?? true {
                    if resampler != nil {
                        try convert(nil)
                        swr_free(&resampler)
                    }
                    var mono = AVChannelLayout()
                    av_channel_layout_default(&mono, 1)
                    var layout = frame.pointee.ch_layout
                    if layout.order == AV_CHANNEL_ORDER_UNSPEC { av_channel_layout_default(&layout, layout.nb_channels) }
                    try AudioDecodeError.check(
                        swr_alloc_set_opts2(&resampler, &mono, AV_SAMPLE_FMT_FLT, sampleRate,
                                            &layout, AVSampleFormat(frame.pointee.format), frame.pointee.sample_rate, 0, nil),
                        "Audio resampling")
                    try AudioDecodeError.check(swr_init(resampler), "Audio resampling")
                    resamplerInput = input
                }
                let pts = frame.pointee.best_effort_timestamp
                let time = pts == Int64.min ? nil : Double(pts) * timeBase - fileStart
                if origin == nil { origin = time ?? 0 }
                if let time, duration > 0, time / duration - lastReported >= 0.01 {
                    lastReported = time / duration
                    progress?(min(lastReported, 1))
                }
                try convert(frame)
            }
        }

        while true {
            try Task.checkCancellation()
            let status = av_read_frame(format, packet)
            if status == averrorEOF { break }
            try AudioDecodeError.check(status, "Reading \(url.lastPathComponent)")
            if packet?.pointee.stream_index == index {
                // A damaged packet costs a few milliseconds of signal; players skip it too.
                if avcodec_send_packet(decoder, packet) >= 0 { try drainDecoder() }
            }
            av_packet_unref(packet)
        }
        avcodec_send_packet(decoder, nil)
        try drainDecoder()
        if resampler != nil { try convert(nil) }

        var levels = meter.levels
        guard abs(origin ?? 0) <= 6 * 3600 else { throw AudioDecodeError("Audio timestamps are not usable") }
        let lead = Int(((origin ?? 0) / frameDuration).rounded())
        if lead > 0 {
            levels.insert(contentsOf: repeatElement(0, count: lead), at: 0)
        } else if lead < 0 {
            levels.removeFirst(min(-lead, levels.count))
        }
        return levels
    }

    /// FFERRTAG('E','O','F',' ') is a macro Swift cannot import.
    private static let averrorEOF: Int32 = -Int32(bitPattern: 0x2046_4F45)
}

private struct LevelMeter {
    var levels: [Float] = []
    private var sum: Float = 0
    private var count = 0

    mutating func add(_ samples: UnsafeBufferPointer<Float>) {
        guard let base = samples.baseAddress else { return }
        var i = 0
        while i < samples.count {
            let n = min(AudioLevels.samplesPerFrame - count, samples.count - i)
            var squares: Float = 0
            vDSP_svesq(base + i, 1, &squares, vDSP_Length(n))
            sum += squares
            count += n
            i += n
            if count == AudioLevels.samplesPerFrame {
                levels.append(sqrt(sum / Float(count)))
                sum = 0
                count = 0
            }
        }
    }
}
