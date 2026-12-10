/// Time labels and the mapping between seek-bar x positions and media time.
public enum Timeline {
    /// "1:05" or "1:02:03"; pass the media `duration` so short times keep the hour field
    /// in long files and the label does not change width while playing.
    public static func format(_ seconds: Double, duration: Double = 0) -> String {
        let total = Int(seconds.isFinite ? min(max(seconds, 0), 359_999) : 0)
        let (h, m, s) = (total / 3600, total / 60 % 60, total % 60)
        let pad: (Int) -> String = { $0 < 10 ? "0\($0)" : "\($0)" }
        return h > 0 || duration >= 3600 ? "\(h):\(pad(m)):\(pad(s))" : "\(m):\(pad(s))"
    }

    /// "12 min left" or "1 hr 5 min left"; "Watched" once the file counts as finished, nil for an unknown length.
    public static func timeLeft(position: Double, duration: Double) -> String? {
        guard duration > 0, duration.isFinite, position.isFinite else { return nil }
        let left = min(max(duration - position, 0), duration)
        guard left >= duration * ResumePolicy.trailingFraction else { return "Watched" }
        let minutes = Int((min(left, 359_999) / 60).rounded(.up))
        let (h, m) = (minutes / 60, minutes % 60)
        if h == 0 { return "\(m) min left" }
        return m == 0 ? "\(h) hr left" : "\(h) hr \(m) min left"
    }

    /// Media time under `x` on a bar `width` points wide, clamped to the file.
    public static func time(atX x: Double, width: Double, duration: Double) -> Double {
        guard width > 0, duration > 0 else { return 0 }
        return min(max(x / width, 0), 1) * duration
    }

    /// Horizontal position of `time` on a bar `width` points wide, clamped to the bar.
    public static func x(forTime time: Double, width: Double, duration: Double) -> Double {
        guard width > 0, duration > 0, time.isFinite else { return 0 }
        return min(max(time / duration, 0), 1) * width
    }
}
