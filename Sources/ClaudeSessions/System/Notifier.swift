import Foundation
import UserNotifications

/// Local notifications for sessions that need the user.
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()

    /// UNUserNotificationCenter crashes in a process without an app bundle
    /// (e.g. `swift run`), so only use it from the packaged app.
    private var center: UNUserNotificationCenter? {
        guard Bundle.main.bundleIdentifier != nil, Bundle.main.bundleURL.pathExtension == "app" else { return nil }
        return UNUserNotificationCenter.current()
    }

    func configure() {
        center?.delegate = self
    }

    /// Asks for permission if needed. Calls back on the main queue.
    func requestAuthorization(_ completion: @escaping (Bool) -> Void) {
        guard let center else {
            completion(false)
            return
        }
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            DispatchQueue.main.async { completion(granted) }
        }
    }

    func notifyNeedsAttention(_ session: Session) {
        guard let center else { return }
        let content = UNMutableNotificationContent()
        content.title = "\(session.projectName) needs you"
        var lines = ["Claude Code is waiting in \(session.origin.label) · \(session.shortPath)"]
        if let prompt = session.lastPrompt { lines.append("“\(prompt)”") }
        content.body = lines.joined(separator: "\n")
        content.sound = .default
        content.threadIdentifier = session.id
        let request = UNNotificationRequest(identifier: "attention-\(session.id)", content: content, trigger: nil)
        center.add(request)
    }

    // Show banners even though the app counts as active while its menu is open.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound, .list])
    }
}
