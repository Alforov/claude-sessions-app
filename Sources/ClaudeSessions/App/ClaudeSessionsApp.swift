import AppKit

@main
enum Entry {
    static func main() {
        if CLI.run(Array(CommandLine.arguments.dropFirst())) { return }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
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
        StatusItemController.install(store: store, controller: AppController.shared)
        store.start()
    }
}
