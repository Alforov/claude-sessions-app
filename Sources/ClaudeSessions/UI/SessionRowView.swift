import AppKit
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
            .font(.system(size: 11, weight: .semibold))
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

/// The app a session runs in: its icon (when known) and name.
struct OriginBadge: View {
    let origin: Origin
    var appPath: String?

    var body: some View {
        let icon = AppIcons.icon(atPath: appPath)
        HStack(spacing: 4) {
            if let icon {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 15, height: 15)
            }
            Text(origin.label)
                .font(.system(size: 11.5, weight: .medium))
        }
        .lineLimit(1)
        .fixedSize()
        .padding(.leading, icon == nil ? 6 : 3)
        .padding(.trailing, 6)
        .padding(.vertical, 2)
        .foregroundStyle(.secondary)
        .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.07)))
    }
}

/// App icons, cached by path (rows redraw every refresh while the menu is open).
enum AppIcons {
    private static var cache: [String: NSImage] = [:]

    static func icon(atPath path: String?) -> NSImage? {
        guard let path else { return nil }
        if let cached = cache[path] { return cached }
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        let image = NSWorkspace.shared.icon(forFile: path)
        cache[path] = image
        return image
    }
}

/// Hover flags. (ObservableObjects rather than `@State`: on the macOS 27 SDK
/// `@State` is a macro whose plugin ships only with Xcode, and this project
/// builds with the Command Line Tools alone.)
final class HoverState: ObservableObject {
    @Published var hovering = false
}

/// A row action: an SF Symbol that highlights under the pointer and has its
/// own tooltip.
struct RowIconButton: View {
    let symbol: String
    let help: String
    var destructive = false
    let action: () -> Void

    @StateObject private var hover = HoverState()

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(tint)
                .frame(width: 28, height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill((destructive ? Color.red : Color.primary).opacity(hover.hovering ? 0.12 : 0))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover.hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
    }

    private var tint: Color {
        guard hover.hovering else { return .secondary }
        return destructive ? .red : .primary
    }
}

struct SessionRowView: View {
    let session: Session
    let now: Date

    @StateObject private var ui = HoverState()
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
                    OriginBadge(origin: session.origin, appPath: AppJumper.appPath(for: session))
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
                        .padding(.vertical, -5) // taller than the text; don't stretch the row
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
            // The row's tooltip lives on its background: on the row itself it
            // would hide the tooltips of the buttons and labels inside it.
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.primary.opacity(hovering ? 0.06 : 0))
                .padding(.horizontal, 5)
                .help(destination.map { "Click to show this session in \($0)" } ?? "")
        )
        .contentShape(Rectangle())
        .onHover { ui.hovering = $0 }
        .onTapGesture {
            if destination != nil { SessionActions.show(session) }
        }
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

    /// Clicking the row shows the session, so only the other actions get
    /// buttons; the context menu has everything (Show in …, Copy Session ID).
    private var actions: some View {
        HStack(spacing: 2) {
            RowIconButton(symbol: "folder", help: "Open the project folder in Finder") {
                SessionActions.openInFinder(session)
            }
            RowIconButton(symbol: "terminal", help: "Open a new Terminal window in the project folder") {
                SessionActions.openInTerminal(session)
            }
            RowIconButton(symbol: "xmark.circle", help: "Terminate this session and the processes it started…",
                          destructive: true) {
                SessionActions.terminate(session)
            }
            .padding(.leading, 6)
        }
    }
}
