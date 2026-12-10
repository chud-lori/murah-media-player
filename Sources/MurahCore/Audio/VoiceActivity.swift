import Foundation

/// Energy-based voice activity: a frame is speech when it stands well above the noise floor.
public enum VoiceActivity {
    /// Loud and quiet parts must differ by at least this much, or there is nothing to align.
    static let minimumContrast: Float = 12
    /// Peaks quieter than this are treated as silence.
    static let minimumPeak: Float = -60

    /// Returns one flag per level, or nil when the audio has no clear loud/quiet structure
    /// (silence, a steady tone, constant noise).
    public static func detect(levels: [Float]) -> [Bool]? {
        guard levels.count >= 100 else { return nil }
        let decibels = levels.map { 20 * log10(max($0, 1e-5)) }
        let sorted = decibels.sorted()
        let floor = sorted[sorted.count / 10]
        let peak = sorted[sorted.count * 99 / 100]
        guard peak > minimumPeak, peak - floor >= minimumContrast else { return nil }
        let threshold = floor + (peak - floor) * 0.4
        return decibels.map { $0 > threshold }
    }
}
