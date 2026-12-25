import AppKit

/// A menu item that runs a closure.
final class ActionItem: NSMenuItem, NSMenuItemValidation {
    private let handler: () -> Void
    /// Whether the item can be chosen. Menus that enable their items by themselves ask
    /// `validateMenuItem`, so `isEnabled` alone would be switched back on.
    var allowed = true {
        didSet { isEnabled = allowed }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool { allowed }

    init(_ title: String, checked: Bool = false, key: String = "", handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: key)
        target = self
        state = checked ? .on : .off
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    @objc private func run() {
        handler()
    }
}
