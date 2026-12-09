import Foundation

/// State behind the footer toggles.
final class AppController: ObservableObject {
    static let shared = AppController()

    private static let notifyKey = "notifyWhenSessionNeedsMe"

    @Published private(set) var launchAtLogin = LoginItem.isEnabled
    @Published private(set) var loginHint: String?
    @Published private(set) var notifyEnabled = UserDefaults.standard.bool(forKey: AppController.notifyKey)
    @Published private(set) var notifyHint: String?

    init() {
        if LoginItem.needsApproval {
            loginHint = "Approve “Claude Sessions” in System Settings › General › Login Items."
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        switch LoginItem.set(enabled: enabled) {
        case .ok:
            loginHint = nil
        case .needsApproval:
            loginHint = "Approve “Claude Sessions” in System Settings › General › Login Items."
        case .failed:
            loginHint = enabled
                ? "macOS didn't accept the request (common for unsigned apps). Add “Claude Sessions” under System Settings › General › Login Items › Open at Login."
                : "Remove “Claude Sessions” under System Settings › General › Login Items."
        }
        launchAtLogin = LoginItem.isEnabled
    }

    func refreshLoginState() {
        launchAtLogin = LoginItem.isEnabled
        if launchAtLogin { loginHint = nil }
    }

    func setNotify(_ enabled: Bool) {
        guard enabled else {
            store(false)
            notifyHint = nil
            return
        }
        Notifier.shared.requestAuthorization { [weak self] granted in
            guard let self else { return }
            self.store(granted)
            self.notifyHint = granted
                ? nil
                : "Notifications are off for Claude Sessions. Allow them in System Settings › Notifications."
        }
    }

    private func store(_ enabled: Bool) {
        notifyEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.notifyKey)
    }
}
