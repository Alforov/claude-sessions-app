import AppKit
import Combine
import SwiftUI

/// The menu-bar icon and the popover with the session list.
///
/// (SwiftUI's MenuBarExtra can't be closed from code without its icon getting
/// out of step, and actions like "Show in Zed" need to close the menu.)
final class StatusItemController: NSObject, NSPopoverDelegate {
    private(set) static var shared: StatusItemController?

    private let store: SessionStore
    private let controller: AppController
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    private var iconSubscription: AnyCancellable?
    /// When the popover last closed. A click on the icon while the popover is
    /// open closes it (transient behaviour) before our action runs; without
    /// this the same click would reopen it.
    private var lastClosed = Date.distantPast

    static func install(store: SessionStore, controller: AppController) {
        shared = StatusItemController(store: store, controller: controller)
    }

    private init(store: SessionStore, controller: AppController) {
        self.store = store
        self.controller = controller
        super.init()

        let hosting = NSHostingController(rootView: MenuContentView(store: store, controller: controller))
        hosting.sizingOptions = [.preferredContentSize]
        popover.contentViewController = hosting
        popover.behavior = .transient
        popover.delegate = self

        if let button = statusItem.button {
            button.target = self
            button.action = #selector(toggle(_:))
            button.sendAction(on: [.leftMouseDown, .rightMouseDown])
        }
        let model = store.menuBar
        iconSubscription = model.$count.combineLatest(model.$needsAttention)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] count, attention in self?.updateIcon(count: count, attention: attention) }
    }

    private func updateIcon(count: Int, attention: Bool) {
        guard let button = statusItem.button else { return }
        let image = MenuBarIcon.image(count: count, attention: attention)
        button.image = image
        button.setAccessibilityLabel(image.accessibilityDescription)
        button.toolTip = attention ? "Claude Sessions: a session needs you" : "Claude Sessions"
    }

    @objc private func toggle(_ sender: Any?) {
        if popover.isShown {
            close()
        } else if Date().timeIntervalSince(lastClosed) > 0.3 {
            show()
        }
    }

    func show() {
        guard let button = statusItem.button, !popover.isShown else { return }
        controller.refreshLoginState()
        activateApp()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        button.highlight(true)
    }

    func close() {
        guard popover.isShown else { return }
        popover.performClose(nil)
    }

    // MARK: NSPopoverDelegate

    func popoverWillShow(_ notification: Notification) {
        store.setMenuVisible(true)
    }

    func popoverDidClose(_ notification: Notification) {
        lastClosed = Date()
        statusItem.button?.highlight(false)
        store.setMenuVisible(false)
    }
}

/// Closes the session list, e.g. before bringing another app forward.
enum MenuPopover {
    static func close() {
        if Thread.isMainThread {
            StatusItemController.shared?.close()
        } else {
            DispatchQueue.main.async { StatusItemController.shared?.close() }
        }
    }
}
