import CoreGraphics

/// Frames of the overlays each feature stacks over the video, so none overlap or cover the control bar.
public struct OverlayLayout: Equatable, Sendable {
    public static let controlBarHeight: CGFloat = 72
    static let skipSize = CGSize(width: 150, height: 36)
    static let titleBarHeight: CGFloat = 28
    static let margin: CGFloat = 20

    /// Bottom right, just above the control bar.
    public let skipButton: CGRect

    public init(bounds: CGRect) {
        skipButton = CGRect(x: bounds.maxX - Self.margin - Self.skipSize.width, y: bounds.minY + Self.controlBarHeight + 8,
                            width: Self.skipSize.width, height: Self.skipSize.height)
    }
}
