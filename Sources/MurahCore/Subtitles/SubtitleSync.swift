import Accelerate
import Foundation

public struct SyncResult: Sendable, Equatable {
    /// Seconds to add to every subtitle time: the value for mpv's `sub-delay`.
    public let offset: Double
    /// Correlation between speech and subtitle timing at that offset, up to 1.
    public let score: Double
    /// How far the best offset stands above the typical one, in robust standard deviations.
    public let prominence: Double
}

public enum SubtitleSyncError: Error, CustomStringConvertible, Sendable, Equatable {
    case noCues, noSpeech, noMatch, fileTooLarge

    public var description: String {
        switch self {
        case .noCues: "The subtitle file has no timed lines"
        case .noSpeech: "No clear speech found in the audio"
        case .noMatch: "Could not match the subtitles to the speech"
        case .fileTooLarge: "The subtitle file is too large"
        }
    }
}

/// Aligns subtitles to the audio: cross-correlate speech activity with subtitle on/off timing
/// and take the shift with the strongest agreement.
public enum SubtitleSync {
    public static let maxOffset = 60.0
    /// Unrelated timings peak at 2 to 3.5 and true matches at 16 or more on synthetic tests.
    static let minimumProminence = 6.0

    /// Decodes the audio, detects speech and aligns `subtitles` to it. Runs for seconds on a
    /// feature film, so call it off the main actor; it honours task cancellation.
    public static func sync(media: URL, audioStream: Int? = nil, subtitles: URL,
                            progress: (@Sendable (Double) -> Void)? = nil) throws -> SyncResult {
        let cues = try SubtitleParser.parse(subtitles)
        guard !cues.isEmpty else { throw SubtitleSyncError.noCues }
        let levels = try AudioLevels.decode(media, streamIndex: audioStream, progress: progress)
        guard let speech = VoiceActivity.detect(levels: levels) else { throw SubtitleSyncError.noSpeech }
        return try offset(speech: speech, cues: cues)
    }

    public static func offset(speech: [Bool], cues: [SubtitleCue], frameDuration: Double = AudioLevels.frameDuration,
                              maxOffset: Double = maxOffset) throws -> SyncResult {
        let cues = cues.filter { $0.start.isFinite && $0.end.isFinite }
        guard !cues.isEmpty else { throw SubtitleSyncError.noCues }
        guard speech.contains(true), speech.contains(false) else { throw SubtitleSyncError.noSpeech }

        var subtitle = signal(cues, frameDuration: frameDuration, limit: speech.count + Int(maxOffset / frameDuration))
        guard subtitle.contains(0) else { throw SubtitleSyncError.noCues }
        let audio = centered(speech.map { $0 ? 1 : 0 })
        subtitle = centered(subtitle)

        // c[k] = sum over n of audio[n + k] * subtitle[n]; a positive k means the speech comes later.
        let correlation = crossCorrelate(audio, subtitle)
        let window = min(Int(maxOffset / frameDuration), correlation.count / 2 - 1)
        let lags = Array(-window...window)
        let values = lags.map { correlation[($0 + correlation.count) % correlation.count] }
        guard let best = values.indices.max(by: { values[$0] < values[$1] }) else { throw SubtitleSyncError.noMatch }

        let sorted = values.sorted()
        let median = sorted[sorted.count / 2]
        let deviations = values.map { abs($0 - median) }.sorted()
        let spread = 1.4826 * Double(deviations[deviations.count / 2])
        let prominence = spread > 0 ? Double(values[best] - median) / spread : 0
        // A peak on the edge of the window means the true offset lies outside it.
        guard prominence >= minimumProminence, abs(lags[best]) < window else { throw SubtitleSyncError.noMatch }

        let energy = Double(sumOfSquares(audio)) * Double(sumOfSquares(subtitle))
        return SyncResult(offset: Double(lags[best]) * frameDuration,
                          score: Double(values[best]) / energy.squareRoot(),
                          prominence: prominence)
    }

    /// 1 while a cue shows, per frame. Cues past `limit` frames cannot meet the audio, so they cost no memory.
    static func signal(_ cues: [SubtitleCue], frameDuration: Double, limit: Int) -> [Float] {
        let frame = { (time: Double) in Int(min(max((time / frameDuration).rounded(), 0), Double(limit))) }
        var signal = [Float](repeating: 0, count: max(frame(cues.map(\.end).max() ?? 0), 1))
        for cue in cues {
            let start = frame(cue.start)
            let end = frame(cue.end)
            if start < end { for i in start..<end { signal[i] = 1 } }
        }
        return signal
    }

    private static func centered(_ x: [Float]) -> [Float] {
        var mean: Float = 0
        vDSP_meanv(x, 1, &mean, vDSP_Length(x.count))
        return x.map { $0 - mean }
    }

    private static func sumOfSquares(_ x: [Float]) -> Float {
        var total: Float = 0
        vDSP_svesq(x, 1, &total, vDSP_Length(x.count))
        return total
    }

    /// Linear cross-correlation through a real FFT; lag k sits at index k, lag -k at count - k.
    static func crossCorrelate(_ a: [Float], _ b: [Float]) -> [Float] {
        let log2n = vDSP_Length(Int(ceil(log2(Double(a.count + b.count)))))
        let size = 1 << Int(log2n)
        let half = size / 2
        guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else { return [] }
        defer { vDSP_destroy_fftsetup(setup) }

        func spectrum(_ x: [Float]) -> (re: [Float], im: [Float]) {
            var padded = x + [Float](repeating: 0, count: size - x.count)
            var re = [Float](repeating: 0, count: half)
            var im = [Float](repeating: 0, count: half)
            re.withUnsafeMutableBufferPointer { re in
                im.withUnsafeMutableBufferPointer { im in
                    var split = DSPSplitComplex(realp: re.baseAddress!, imagp: im.baseAddress!)
                    padded.withUnsafeMutableBytes {
                        vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1, vDSP_Length(half))
                    }
                    vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(kFFTDirection_Forward))
                }
            }
            return (re, im)
        }

        var (aRe, aIm) = spectrum(a)
        var (bRe, bIm) = spectrum(b)
        var re = [Float](repeating: 0, count: half)
        var im = [Float](repeating: 0, count: half)
        var output = [Float](repeating: 0, count: size)
        aRe.withUnsafeMutableBufferPointer { aRe in aIm.withUnsafeMutableBufferPointer { aIm in
        bRe.withUnsafeMutableBufferPointer { bRe in bIm.withUnsafeMutableBufferPointer { bIm in
        re.withUnsafeMutableBufferPointer { re in im.withUnsafeMutableBufferPointer { im in
            var sa = DSPSplitComplex(realp: aRe.baseAddress!, imagp: aIm.baseAddress!)
            var sb = DSPSplitComplex(realp: bRe.baseAddress!, imagp: bIm.baseAddress!)
            var product = DSPSplitComplex(realp: re.baseAddress!, imagp: im.baseAddress!)
            vDSP_zvcmul(&sb, 1, &sa, 1, &product, 1, vDSP_Length(half))
            // Packed format: slot 0 holds the real DC and Nyquist terms, which multiply separately.
            re[0] = aRe[0] * bRe[0]
            im[0] = aIm[0] * bIm[0]
            vDSP_fft_zrip(setup, &product, 1, log2n, FFTDirection(kFFTDirection_Inverse))
            output.withUnsafeMutableBytes {
                vDSP_ztoc(&product, 1, $0.bindMemory(to: DSPComplex.self).baseAddress!, 2, vDSP_Length(half))
            }
        }}}}}}
        // Forward transforms each scale by 2 and the inverse by the size.
        return vDSP.multiply(1 / Float(4 * size), output)
    }
}
