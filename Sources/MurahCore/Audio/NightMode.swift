/// Late-night listening: compress loud peaks, then lift the result so dialogue stays audible.
@MainActor
public enum NightMode {
    public static let label = "night"
    /// Above -26 dB the level grows 4:1; makeup gain of 4 (+12 dB) brings quiet speech back up.
    public static let filter = "@\(label):lavfi=[acompressor=threshold=0.05:ratio=4:attack=10:release=300:makeup=4]"

    public static func isOn(_ player: MPVController) -> Bool {
        player.property("af")?.array?.contains { $0["label"]?.string == label } ?? false
    }

    public static func set(_ on: Bool, on player: MPVController) throws {
        guard on != isOn(player) else { return }
        try player.command("af", on ? "add" : "remove", on ? filter : "@\(label)")
    }
}
