import AppKit
import MurahCore
import Observation
import SwiftUI

/// Shared state of the controls: auto-hide and the current file's thumbnail source.
@MainActor
@Observable
final class ControlsModel {
    private(set) var isVisible = true
    var isPaused = false
    var isIdle = true
    var isHoveringControls = false
    var thumbnails: ThumbnailProvider?
    @ObservationIgnored var onVisibilityChange: @MainActor (Bool) -> Void = { _ in }
    @ObservationIgnored private var hideTask: Task<Void, Never>?

    /// Shows the controls and hides them again after 2 s without input while playing.
    func activity() {
        setVisible(true)
        hideTask?.cancel()
        guard !isPaused, !isIdle else { return }
        hideTask = Task { [weak self] in
            guard (try? await Task.sleep(for: .seconds(2))) != nil else { return }
            self?.hide()
        }
    }

    func hide() {
        guard !isPaused, !isIdle, !isHoveringControls else { return }
        hideTask?.cancel()
        setVisible(false)
    }

    private func setVisible(_ visible: Bool) {
        guard visible != isVisible else { return }
        isVisible = visible
        onVisibilityChange(visible)
    }
}

/// Hosts the controls, OSD and idle prompt over the video. Points outside them fall through to
/// the views below, so the video, drops and other overlays still get their clicks.
final class PlayerOverlayView: NSView {
    private let model: ControlsModel
    private let modes: WindowModes
    private let osd: OverlayHostingView<OSDView>
    private let idle: OverlayHostingView<IdlePrompt>
    private let controls: OverlayHostingView<ControlsOverlay>
    private var doubleClickMonitor: Any?

    private static let previewSpace: CGFloat = 160
    private static let idleSize = NSSize(width: 320, height: 180)

    init(context: PlayerContext, model: ControlsModel, modes: WindowModes) {
        self.model = model
        self.modes = modes
        osd = OverlayHostingView(rootView: OSDView(context: context))
        idle = OverlayHostingView(rootView: IdlePrompt(model: model))
        controls = OverlayHostingView(rootView: ControlsOverlay(context: context, model: model, modes: modes))
        super.init(frame: .zero)

        osd.isInteractive = { false }
        idle.isInteractive = { model.isIdle }
        controls.isInteractive = { model.isVisible && !model.isIdle }
        controls.interactiveHeight = ControlBar.height
        [osd, idle, controls].forEach(addSubview)
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        model.onVisibilityChange = { [weak self] in self?.visibilityChanged($0) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        osd.frame = bounds
        controls.frame = NSRect(x: 0, y: 0, width: bounds.width, height: ControlBar.height + Self.previewSpace)
        idle.frame = NSRect(
            x: (bounds.width - Self.idleSize.width) / 2, y: (bounds.height - Self.idleSize.height) / 2,
            width: Self.idleSize.width, height: Self.idleSize.height)
    }

    override func mouseMoved(with event: NSEvent) { model.activity() }
    override func mouseEntered(with event: NSEvent) { model.activity() }
    override func mouseExited(with event: NSEvent) { model.hide() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window, doubleClickMonitor == nil else { return }
        window.isMovableByWindowBackground = true
        modes.attach(window)
        doubleClickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            if event.clickCount == 2, let self, event.window === window, isOverVideo(event) { modes.toggleFullScreen() }
            return event
        }
    }

    private func isOverVideo(_ event: NSEvent) -> Bool {
        guard let content = window?.contentView, let frameView = content.superview else { return false }
        let hit = content.hitTest(frameView.convert(event.locationInWindow, from: nil))
        return hit === content || hit is VideoView
    }

    private func visibilityChanged(_ visible: Bool) {
        window?.standardWindowButton(.closeButton)?.superview?.animator().alphaValue = visible ? 1 : 0
        if !visible { NSCursor.setHiddenUntilMouseMoves(true) }
    }
}

/// A hosting view that only takes clicks while `isInteractive` and within its bottom
/// `interactiveHeight` points, so transparent areas never swallow clicks.
final class OverlayHostingView<Content: View>: NSHostingView<Content> {
    var isInteractive: @MainActor () -> Bool = { true }
    var interactiveHeight: CGFloat = .greatestFiniteMagnitude

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        let fromBottom = isFlipped ? bounds.height - local.y : local.y
        guard isInteractive(), fromBottom <= interactiveHeight else { return nil }
        return super.hitTest(point)
    }

    override var mouseDownCanMoveWindow: Bool { false }
}
