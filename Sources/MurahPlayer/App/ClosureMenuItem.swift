import AppKit

/// Menu item that runs a closure, so features need no @objc responder plumbing.
final class ClosureMenuItem: NSMenuItem {
    private let handler: @MainActor () -> Void

    init(title: String, keyEquivalent: String = "", handler: @escaping @MainActor () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: keyEquivalent)
        target = self
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @MainActor @objc private func run() { handler() }
}

/// Refreshes a menu each time it opens, so dynamic titles, lists and check marks stay current.
class MenuUpdater: NSObject, NSMenuDelegate {
    private let update: @MainActor (NSMenu) -> Void

    init(_ update: @escaping @MainActor (NSMenu) -> Void) {
        self.update = update
    }

    func menuNeedsUpdate(_ menu: NSMenu) { update(menu) }
}

/// For menus without shortcuts, so a key press does not rebuild them while AppKit searches for a match.
final class ShortcutFreeMenuUpdater: MenuUpdater {
    @objc func menuHasKeyEquivalent(_ menu: NSMenu, for event: NSEvent, target: AutoreleasingUnsafeMutablePointer<AnyObject?>,
                                    action: UnsafeMutablePointer<Selector?>) -> Bool {
        false
    }
}
