import SwiftUI

@main
enum Entry {
    static func main() {
        if CLI.run(Array(CommandLine.arguments.dropFirst())) { return }
        ClaudeSessionsApp.main()
    }
}

struct ClaudeSessionsApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    // Plain references: the scene itself must not re-render on every scan.
    // The views below observe what they display.
    private let store = SessionStore.shared
    private let controller = AppController.shared

    var body: some Scene {
        MenuBarExtra {
            MenuContentView(store: store, controller: controller)
        } label: {
            MenuBarLabel(model: store.menuBar)
        }
        .menuBarExtraStyle(.window)
    }
}

struct MenuBarLabel: View {
    @ObservedObject var model: MenuBarModel

    var body: some View {
        Image(nsImage: MenuBarIcon.image(count: model.count, attention: model.needsAttention))
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        Notifier.shared.configure()
        let store = SessionStore.shared
        store.onNeedsAttention = { session in
            guard AppController.shared.notifyEnabled else { return }
            Notifier.shared.notifyNeedsAttention(session)
        }
        store.start()
    }
}
