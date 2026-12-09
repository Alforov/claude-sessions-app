import Foundation

/// State behind the footer toggles.
final class AppController: ObservableObject {
    static let shared = AppController()

    private static let notifyKey = "notifyWhenSessionNeedsMe"

    @Published private(set) var launchAtLogin = LoginItem.isEnabled
    @Published private(set) var loginHint: String?
    @Published private(set) var notifyEnabled = UserDefaults.standard.bool(forKey: AppController.notifyKey)
    @Published private(set) var notifyHint: String?
    /// Shown in the footer after "Show in …" couldn't do everything.
    @Published private(set) var jumpHint: JumpHint?

    struct JumpHint: Equatable {
        enum Action: Equatable { case openAutomationSettings, requestAccessibility, none }
        let text: String
        let action: Action
    }

    private static let skipAccessibilityHintKey = "skipAccessibilityHint"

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

    func noteJump(_ outcome: AppJumper.Outcome) {
        switch outcome {
        case .exact, .appOnly(nil):
            jumpHint = nil
        case .appOnly(.automationDenied(let app)?):
            jumpHint = JumpHint(
                text: "To jump to the exact \(app) tab, allow Claude Sessions to control \(app) in System Settings › Privacy & Security › Automation.",
                action: .openAutomationSettings)
        case .appOnly(.needsAccessibility(let app)?):
            guard !UserDefaults.standard.bool(forKey: Self.skipAccessibilityHintKey) else { return }
            jumpHint = JumpHint(
                text: "\(app) has several windows. To bring the session's window forward, allow Claude Sessions under Privacy & Security › Accessibility.",
                action: .requestAccessibility)
        case .appOnly(.tmuxDetached?):
            jumpHint = JumpHint(text: "Selected the session's tmux pane, but that tmux session isn't attached in any terminal.", action: .none)
        case .unavailable(let reason):
            jumpHint = JumpHint(text: reason, action: .none)
        }
    }

    func dismissJumpHint() {
        if jumpHint?.action == .requestAccessibility {
            UserDefaults.standard.set(true, forKey: Self.skipAccessibilityHintKey)
        }
        jumpHint = nil
    }

    func performJumpHintAction() {
        switch jumpHint?.action {
        case .openAutomationSettings?: SystemSettings.openAutomation()
        case .requestAccessibility?: AppJumper.requestAccessibility()
        default: break
        }
        jumpHint = nil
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
