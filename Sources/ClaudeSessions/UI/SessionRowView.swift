import SwiftUI

extension SessionState {
    var color: Color {
        switch self {
        case .working: return .blue
        case .yourTurn: return .green
        case .needsAttention: return .orange
        case .idle: return .gray
        }
    }
}

struct StatusChip: View {
    let state: SessionState
    let exact: Bool

    var body: some View {
        Text(state.label)
            .font(.system(size: 10, weight: .semibold))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .foregroundStyle(state.color)
            .background(Capsule().fill(state.color.opacity(exact ? 0.16 : 0)))
            .overlay(
                Capsule().strokeBorder(
                    state.color.opacity(exact ? 0 : 0.6),
                    style: StrokeStyle(lineWidth: 1, dash: [2, 2])
                )
            )
            .help(exact
                ? "Reported by Claude Code hooks"
                : "Estimated from activity. Install hooks and restart this session for exact status.")
    }
}

struct OriginBadge: View {
    let origin: Origin

    var body: some View {
        Text(origin.label)
            .font(.system(size: 10, weight: .medium))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .foregroundStyle(.secondary)
            .background(RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.07)))
    }
}

/// Per-row UI state. (An ObservableObject rather than `@State`: on the macOS 27
/// SDK `@State` is a macro whose plugin ships only with Xcode, and this
/// project builds with the Command Line Tools alone.)
final class RowUIState: ObservableObject {
    @Published var hovering = false
    @Published var copied = false
}

struct SessionRowView: View {
    let session: Session
    let now: Date

    @StateObject private var ui = RowUIState()
    private var hovering: Bool { ui.hovering }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Circle()
                .fill(session.state.color)
                .frame(width: 8, height: 8)
                .padding(.top, 5)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(session.projectName)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    OriginBadge(origin: session.origin)
                    Spacer(minLength: 6)
                    StatusChip(state: session.state, exact: session.stateSource.isExact)
                }

                Text(session.shortPath)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(session.cwd)

                HStack(spacing: 4) {
                    Text(metaLine)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    actions
                        .opacity(hovering ? 1 : 0)
                        .allowsHitTesting(hovering)
                }
                .font(.system(size: 11))
                .foregroundStyle(.secondary)

                if let prompt = session.lastPrompt {
                    Text("“\(prompt)”")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.primary.opacity(hovering ? 0.06 : 0))
                .padding(.horizontal, 5)
        )
        .contentShape(Rectangle())
        .onHover { ui.hovering = $0 }
        .onTapGesture {
            if destination != nil { SessionActions.show(session) }
        }
        .help(destination.map { "Click to show this session in \($0)" } ?? "")
        .contextMenu {
            if let destination {
                Button("Show in \(destination)") { SessionActions.show(session) }
                Divider()
            }
            Button("Open Folder in Finder") { SessionActions.openInFinder(session) }
            Button("Open in Terminal") { SessionActions.openInTerminal(session) }
            Button("Copy Session ID") { SessionActions.copySessionID(session) }
                .disabled(session.sessionID == nil)
            Divider()
            Button("Terminate Session…") { SessionActions.terminate(session) }
            Divider()
            Text("PID \(session.pid)")
        }
    }

    private var destination: String? { AppJumper.destinationName(for: session) }

    private var metaLine: String {
        var parts = [Format.uptime(since: session.startTime, now: now)]
        if let activity = Format.activity(session.lastActivity, now: now, working: session.state == .working) { parts.append(activity) }
        return parts.joined(separator: " · ")
    }

    private var actions: some View {
        HStack(spacing: 2) {
            if let destination {
                iconButton("arrow.up.forward.app", help: "Show in \(destination)") {
                    SessionActions.show(session)
                }
            }
            iconButton("folder", help: "Open folder in Finder") {
                SessionActions.openInFinder(session)
            }
            iconButton("terminal", help: "Open in Terminal") {
                SessionActions.openInTerminal(session)
            }
            iconButton(ui.copied ? "checkmark" : "doc.on.doc",
                       help: session.sessionID.map { "Copy session ID (\($0))" } ?? "Session ID unknown") {
                SessionActions.copySessionID(session)
                ui.copied = true
                let ui = self.ui
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { ui.copied = false }
            }
            .disabled(session.sessionID == nil)
            iconButton("xmark.circle", help: "Terminate this session and the processes it started…") {
                SessionActions.terminate(session)
            }
        }
    }

    private func iconButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .medium))
                .frame(width: 22, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(help)
    }
}
