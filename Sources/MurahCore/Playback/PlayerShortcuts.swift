/// A menu key equivalent without AppKit, so the shortcut map can be tested headless.
public struct KeyShortcut: Hashable, Sendable {
    public struct Modifiers: OptionSet, Hashable, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }

        public static let shift = Modifiers(rawValue: 1 << 0)
        public static let option = Modifiers(rawValue: 1 << 1)
        public static let control = Modifiers(rawValue: 1 << 2)
        public static let command = Modifiers(rawValue: 1 << 3)
    }

    // AppKit's function-key characters (NSRightArrowFunctionKey and friends).
    public static let up = "\u{F700}"
    public static let down = "\u{F701}"
    public static let left = "\u{F702}"
    public static let right = "\u{F703}"
    public static let backspace = "\u{8}"

    public let key: String
    public let modifiers: Modifiers

    public init(_ key: String, _ modifiers: Modifiers = []) {
        self.key = key
        self.modifiers = modifiers
    }
}

/// Every keyboard action of the Playback and View menus with its default key.
public enum PlayerAction: CaseIterable, Sendable {
    case togglePause, forward, back, jumpForward, jumpBack, nextFrame, previousFrame
    case faster, slower, normalSpeed, abLoop, screenshot, volumeUp, volumeDown, mute
    case fullScreen, floatOnTop, miniPlayer, halfSize, normalSize, doubleSize

    public var shortcut: KeyShortcut {
        switch self {
        case .togglePause: KeyShortcut(" ")
        case .forward: KeyShortcut(KeyShortcut.right)
        case .back: KeyShortcut(KeyShortcut.left)
        case .jumpForward: KeyShortcut(KeyShortcut.right, .shift)
        case .jumpBack: KeyShortcut(KeyShortcut.left, .shift)
        case .nextFrame: KeyShortcut(".")
        case .previousFrame: KeyShortcut(",")
        case .faster: KeyShortcut("]")
        case .slower: KeyShortcut("[")
        case .normalSpeed: KeyShortcut(KeyShortcut.backspace)
        case .abLoop: KeyShortcut("l")
        case .screenshot: KeyShortcut("s")
        case .volumeUp: KeyShortcut(KeyShortcut.up)
        case .volumeDown: KeyShortcut(KeyShortcut.down)
        case .mute: KeyShortcut("m")
        case .fullScreen: KeyShortcut("f")
        case .floatOnTop: KeyShortcut("t", .shift)
        case .miniPlayer: KeyShortcut("p", [.control, .command])
        case .halfSize: KeyShortcut("0", .command)
        case .normalSize: KeyShortcut("1", .command)
        case .doubleSize: KeyShortcut("2", .command)
        }
    }
}
