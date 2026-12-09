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
        center.add(request) { error in
            if let error { NSLog("Claude Sessions: notification failed: %@", error.localizedDescription) }
        }
    }

    /// Describes macOS's notification settings for the app, for `--notifications`.
    /// Blocks until the answers arrive. Returns nil outside the app bundle.
    func diagnostics(sendTest: Bool) -> String? {
        guard let center else { return nil }
        func name(_ setting: UNNotificationSetting) -> String {
            switch setting {
            case .enabled: return "on"
            case .disabled: return "off"
            case .notSupported: return "not supported"
            @unknown default: return "unknown"
            }
        }
        func name(_ status: UNAuthorizationStatus) -> String {
            switch status {
            case .notDetermined: return "not asked yet"
            case .denied: return "denied"
            case .authorized: return "allowed"
            case .provisional: return "provisional"
            @unknown default: return "unknown"
            }
        }
        func name(_ style: UNAlertStyle) -> String {
            switch style {
            case .none: return "none"
            case .banner: return "banners"
            case .alert: return "alerts"
            @unknown default: return "unknown"
            }
        }
        let done = DispatchSemaphore(value: 0)
        var lines: [String] = []
        center.getNotificationSettings { settings in
            lines.append("permission:    \(name(settings.authorizationStatus))")
            lines.append("style:         \(name(settings.alertStyle))")
            lines.append("alerts:        \(name(settings.alertSetting))")
            lines.append("sound:         \(name(settings.soundSetting))")
            lines.append("notif. center: \(name(settings.notificationCenterSetting))")
            done.signal()
        }
        done.wait()
        center.getDeliveredNotifications { delivered in
            lines.append("delivered:     \(delivered.count) in Notification Centre")
            for n in delivered.prefix(5) {
                lines.append("  \(n.date.formatted(date: .omitted, time: .standard))  \(n.request.content.title)")
            }
            done.signal()
        }
        done.wait()
        if sendTest {
            let content = UNMutableNotificationContent()
            content.title = "Claude Sessions test"
            content.body = "Notifications from Claude Sessions are working."
            content.sound = .default
            let request = UNNotificationRequest(identifier: "test-\(UUID().uuidString)", content: content, trigger: nil)
            center.add(request) { error in
                lines.append("test:          \(error.map { "failed: \($0.localizedDescription)" } ?? "posted")")
                done.signal()
            }
            done.wait()
        }
        return lines.joined(separator: "\n")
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
