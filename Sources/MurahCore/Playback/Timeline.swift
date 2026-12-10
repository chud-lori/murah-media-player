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
