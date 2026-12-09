import SwiftUI

struct MenuContentView: View {
    @ObservedObject var store: SessionStore
    @ObservedObject var controller: AppController

    private let maxVisibleRows = 6

    var body: some View {
        VStack(spacing: 0) {
            header
            if store.hasLoaded, let banner = hookBanner {
                banner
            }
            Divider()
            sessionList
            Divider()
            FooterView(store: store, controller: controller)
        }
        .frame(width: 420)
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Claude Sessions")
                .font(.system(size: 13, weight: .semibold))
            Spacer()
            Text(summary)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 9)
    }

    private var summary: String {
        let count = store.sessions.count
        guard store.hasLoaded else { return "Scanning…" }
        guard count > 0 else { return "No sessions" }
        var text = count == 1 ? "1 session" : "\(count) sessions"
        let waiting = store.sessions.filter { $0.state == .needsAttention }.count
        if waiting > 0 { text += " · \(waiting) need\(waiting == 1 ? "s" : "") you" }
        return text
    }

    // MARK: Hook banner

    private var hookBanner: AnyView? {
        switch store.hookState {
        case .installed:
            return nil
        case .notInstalled:
            return banner(
                "Status is estimated from activity. Install hooks for exact status.",
                button: "Install hooks…"
            )
        case .partial:
            return banner("Some of the Claude Sessions hooks are missing.", button: "Repair hooks…")
        case .outdated:
            return banner("The installed hook script is out of date.", button: "Update hooks…")
        case .unreadable:
            return AnyView(bannerBody(
                Text("~/.claude/settings.json isn't valid JSON, so hooks can't be checked or installed.")
            ))
        }
    }

    private func banner(_ text: String, button: String) -> AnyView {
        AnyView(bannerBody(
            HStack(spacing: 8) {
                Text(text).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Button(button) { HookDialogs.install(store: store) }
                    .controlSize(.small)
            }
        ))
    }

    private func bannerBody<Content: View>(_ content: Content) -> some View {
        content
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color.orange.opacity(0.10)))
            .padding(.horizontal, 10)
            .padding(.bottom, 9)
    }

    // MARK: Sessions

    @ViewBuilder
    private var sessionList: some View {
        if !store.hasLoaded {
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 28)
        } else if store.sessions.isEmpty {
            VStack(spacing: 6) {
                Image(systemName: "terminal")
                    .font(.system(size: 22))
                    .foregroundStyle(.tertiary)
                Text("No Claude Code sessions running")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 28)
        } else if store.sessions.count > maxVisibleRows {
            ScrollView {
                rows
            }
            .frame(height: 440)
        } else {
            rows
        }
    }

    private var rows: some View {
        VStack(spacing: 0) {
            ForEach(store.sessions) { session in
                SessionRowView(session: session, now: store.now)
                if session.id != store.sessions.last?.id {
                    Divider().padding(.leading, 30).padding(.trailing, 12)
                }
            }
        }
        .padding(.vertical, 4)
    }
}

struct FooterView: View {
    @ObservedObject var store: SessionStore
    @ObservedObject var controller: AppController

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Toggle("Launch at login", isOn: Binding(
                get: { controller.launchAtLogin },
                set: { controller.setLaunchAtLogin($0) }
            ))
            if let hint = controller.loginHint {
                hintRow(hint, button: "Open Login Items") { LoginItem.openSystemSettings() }
            }

            Toggle("Notify when a session needs me", isOn: Binding(
                get: { controller.notifyEnabled },
                set: { controller.setNotify($0) }
            ))
            if let hint = controller.notifyHint {
                hintRow(hint, button: "Open Notifications") { SystemSettings.openNotifications() }
            }

            if let hint = controller.jumpHint {
                jumpHintRow(hint)
            }

            HStack(spacing: 8) {
                hookButtons
                Spacer()
                Button("About") { AboutPanel.show() }
                Button("Quit") { NSApp.terminate(nil) }
                    .keyboardShortcut("q")
            }
            .padding(.top, 2)
        }
        .toggleStyle(.checkbox)
        .controlSize(.small)
        .font(.system(size: 12))
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var hookButtons: some View {
        switch store.hookState {
        case .notInstalled:
            Button("Install hooks…") { HookDialogs.install(store: store) }
        case .installed:
            Button("Uninstall hooks") { HookDialogs.uninstall(store: store) }
        case .partial, .outdated:
            Button(store.hookState == .outdated ? "Update hooks…" : "Repair hooks…") {
                HookDialogs.install(store: store)
            }
            Button("Uninstall hooks") { HookDialogs.uninstall(store: store) }
        case .unreadable:
            EmptyView()
        }
    }

    private func jumpHintRow(_ hint: AppController.JumpHint) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(hint.text)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                switch hint.action {
                case .openAutomationSettings:
                    Button("Open Automation Settings") { controller.performJumpHintAction() }
                case .requestAccessibility:
                    Button("Allow…") { controller.performJumpHintAction() }
                case .none:
                    EmptyView()
                }
                Button(hint.action == .none ? "OK" : "Not Now") { controller.dismissJumpHint() }
            }
        }
    }

    private func hintRow(_ text: String, button: String, action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(text)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button(button, action: action)
        }
        .padding(.leading, 20)
    }
}
