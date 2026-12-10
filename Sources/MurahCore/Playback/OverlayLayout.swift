import CoreGraphics

/// Frames of the overlays each feature stacks over the video, so none overlap or cover the control bar.
public struct OverlayLayout: Equatable, Sendable {
    public static let controlBarHeight: CGFloat = 72
    static let idleSize = CGSize(width: 320, height: 180)
    static let continueSize = CGSize(width: 380, height: 230)
    static let skipSize = CGSize(width: 150, height: 36)
    static let minimumContinueHeight: CGFloat = 96
    static let titleBarHeight: CGFloat = 28
    static let margin: CGFloat = 20
    static let gap: CGFloat = 12

    /// The idle "Open..." prompt, above the continue-watching panel when that fits.
    public let idlePrompt: CGRect
    /// Bottom centre while idle; nil when the view is too small to show it below the prompt.
    public let continuePanel: CGRect?
    /// Bottom right, just above the control bar.
    public let skipButton: CGRect

    public init(bounds: CGRect) {
        let idle = CGSize(width: min(Self.idleSize.width, bounds.width), height: min(Self.idleSize.height, bounds.height))
        let panelWidth = min(Self.continueSize.width, bounds.width - 2 * Self.margin)
        let room = bounds.height - Self.titleBarHeight - idle.height - Self.gap - Self.margin
        let panelHeight = min(Self.continueSize.height, room)

        // The prompt keeps the space above the panel even when the panel is empty and hidden.
        var promptArea = bounds
        if panelHeight >= Self.minimumContinueHeight, panelWidth > 0 {
            let panel = CGRect(x: bounds.midX - panelWidth / 2, y: bounds.minY + Self.margin, width: panelWidth, height: panelHeight)
            continuePanel = panel
            promptArea = CGRect(x: bounds.minX, y: panel.maxY + Self.gap, width: bounds.width,
                                height: bounds.maxY - Self.titleBarHeight - panel.maxY - Self.gap)
        } else {
            continuePanel = nil
        }
        idlePrompt = CGRect(x: promptArea.midX - idle.width / 2, y: promptArea.midY - idle.height / 2,
                            width: idle.width, height: idle.height)
        skipButton = CGRect(x: bounds.maxX - Self.margin - Self.skipSize.width, y: bounds.minY + Self.controlBarHeight + 8,
                            width: Self.skipSize.width, height: Self.skipSize.height)
    }
}
