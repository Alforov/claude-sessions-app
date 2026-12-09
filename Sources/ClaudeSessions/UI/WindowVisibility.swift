import AppKit
import SwiftUI

/// The measured height of the menu's content.
struct ContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// Carries the content height to the window without re-rendering the menu.
final class MenuWindowSizing: ObservableObject {
    var height: CGFloat = 0 { didSet { if oldValue != height { onChange?() } } }
    var onChange: (() -> Void)?
}

/// Talks to the window that MenuBarExtra creates for the menu:
/// - reports whether it is on screen, using the window's key and occlusion
///   notifications (MenuBarExtra gives no callback for opening or closing);
/// - keeps it exactly as tall as the content. MenuBarExtra grows the window
///   when the content grows but never shrinks it, which would leave empty
///   bands above and below the list once sessions end.
struct MenuWindowReader: NSViewRepresentable {
    let sizing: MenuWindowSizing
    let onVisibilityChange: (Bool) -> Void

    func makeNSView(context: Context) -> ObserverView {
        let view = ObserverView()
        update(view)
        return view
    }

    func updateNSView(_ view: ObserverView, context: Context) {
        update(view)
    }

    private func update(_ view: ObserverView) {
        view.onVisibilityChange = onVisibilityChange
        view.sizing = sizing
        sizing.onChange = { [weak view] in view?.scheduleFit() }
    }

    final class ObserverView: NSView {
        var onVisibilityChange: ((Bool) -> Void)?
        weak var sizing: MenuWindowSizing?
        private var observers: [NSObjectProtocol] = []
        private var fitScheduled = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else {
                onVisibilityChange?(false)
                return
            }
            let names: [Notification.Name] = [
                NSWindow.didBecomeKeyNotification,
                NSWindow.didResignKeyNotification,
                NSWindow.didChangeOcclusionStateNotification,
                NSWindow.willCloseNotification,
            ]
            for name in names {
                observers.append(NotificationCenter.default.addObserver(
                    forName: name, object: window, queue: .main
                ) { [weak self] note in
                    let closing = note.name == NSWindow.willCloseNotification
                    self?.report(closing: closing)
                    if !closing { self?.scheduleFit() }
                })
            }
            report(closing: false)
            scheduleFit()
        }

        private func report(closing: Bool) {
            guard let window, !closing else {
                onVisibilityChange?(false)
                return
            }
            onVisibilityChange?(window.isVisible && window.occlusionState.contains(.visible))
        }

        /// Resizes on the next run-loop turn, outside SwiftUI's layout pass.
        func scheduleFit() {
            guard !fitScheduled else { return }
            fitScheduled = true
            DispatchQueue.main.async { [weak self] in
                self?.fitScheduled = false
                self?.fit()
            }
        }

        private func fit() {
            guard let window, let height = sizing?.height, height > 1 else { return }
            let content = window.contentRect(forFrameRect: window.frame)
            let target = height.rounded(.up)
            guard abs(content.height - target) >= 1 else { return }
            // Keep the top edge where it is: the menu hangs from the menu bar.
            let fitted = NSRect(x: content.minX, y: content.maxY - target, width: content.width, height: target)
            window.setFrame(window.frameRect(forContentRect: fitted), display: true)
        }

        deinit {
            observers.forEach(NotificationCenter.default.removeObserver)
        }
    }
}
