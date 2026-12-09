import AppKit
import SwiftUI

/// Command-line modes, handy for checking what the app sees:
///
///     ClaudeSessions --list
///     ClaudeSessions --hooks-plan [path]   # print the planned settings change; optionally write the new file to path
///     ClaudeSessions --install-hooks       # same as the menu item, without the dialog
///     ClaudeSessions --uninstall-hooks
///     ClaudeSessions --render <dir> [--demo]  # draw the menu (light + dark) and the menu-bar icon to PNGs
///     ClaudeSessions --notifications [--test] # print the notification permission; optionally post a test notification
///     ClaudeSessions --jump <pid>             # bring the session's app (tab, pane, window) to the front
///     ClaudeSessions --terminate <pid> [--yes] # show what would be stopped; with --yes, stop it
enum CLI {
    /// Returns true when the arguments named a CLI mode (the app then exits).
    static func run(_ args: [String]) -> Bool {
        guard let command = args.first else { return false }
        switch command {
        case "--list":
            list()
        case "--hooks-plan":
            plan(writeTo: args.dropFirst().first)
        case "--install-hooks":
            apply { try HookInstaller.planInstall() }
        case "--uninstall-hooks":
            apply { try HookInstaller.planUninstall() }
        case "--render":
            render(into: args.dropFirst().first(where: { !$0.hasPrefix("--") }) ?? ".", demo: args.contains("--demo"))
        case "--jump":
            jump(pid: args.dropFirst().first)
        case "--terminate":
            terminate(pid: args.dropFirst().first, confirmed: args.contains("--yes"))
        case "--notifications":
            notifications(sendTest: args.contains("--test"))
        case "--version":
            print(version)
        case "--help", "-h":
            print("""
            Claude Sessions \(version)
            Usage: ClaudeSessions [--list | --hooks-plan [path] | --install-hooks | --uninstall-hooks
                                  | --jump <pid> | --terminate <pid> [--yes]
                                  | --notifications [--test] | --render <dir> [--demo] | --version]
            With no arguments, runs the menu-bar app.
            """)
        default:
            return false
        }
        return true
    }

    private static func session(pid argument: String?) -> Session? {
        guard let argument, let pid = pid_t(argument) else {
            print("Give the PID of a session (see --list).")
            return nil
        }
        guard let session = SessionScanner().scan(now: Date()).first(where: { $0.pid == pid }) else {
            print("PID \(pid) isn't a running Claude Code session (see --list).")
            return nil
        }
        return session
    }

    private static func jump(pid: String?) {
        guard let session = session(pid: pid) else { return }
        print("destination: \(AppJumper.destinationName(for: session) ?? "(none)")")
        print("tty: \(session.host.tty ?? "-")  app: \(session.host.appPath ?? "-")  tmux: \(session.host.tmuxPath ?? "-")")
        // Off the main thread, as in the app: activation is dispatched to the main queue.
        var outcome: AppJumper.Outcome?
        DispatchQueue.global().async { outcome = AppJumper.jump(to: session) }
        while outcome == nil { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        print("outcome: \(outcome!)")
    }

    private static func terminate(pid: String?, confirmed: Bool) {
        guard let session = session(pid: pid), let plan = SessionTerminator.plan(for: session) else { return }
        print("session: \(session.projectName) (\(session.origin.label)) in \(session.shortPath)")
        print("claude:  \(plan.root.name) (PID \(plan.root.pid))")
        for proc in plan.descendants { print("child:   \(proc.name) (PID \(proc.pid), parent \(proc.ppid))") }
        guard confirmed else {
            print("\nNothing stopped. Add --yes to terminate these \(plan.descendants.count + 1) processes.")
            return
        }
        let start = Date()
        let outcome = SessionTerminator.execute(plan)
        print(String(format: "\nStopped %d in %.1fs.", outcome.stopped, Date().timeIntervalSince(start)))
        for proc in outcome.survivors { print("still running: \(proc.name) (PID \(proc.pid))") }
    }

    private static func notifications(sendTest: Bool) {
        guard let report = Notifier.shared.diagnostics(sendTest: sendTest) else {
            print("Notifications are only available from the packaged app (Claude Sessions.app).")
            return
        }
        print(report)
    }

    private static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    }

    private static func list() {
        let now = Date()
        let sessions = SessionScanner().scan(now: now)
        let header = ["PID", "STATE", "SOURCE", "ORIGIN", "UPTIME", "ACTIVITY", "FOLDER", "SESSION ID", "LAST PROMPT"]
        let rows: [[String]] = sessions.map { s in
            [
                "\(s.pid)",
                s.state.label,
                "\(s.stateSource)",
                s.origin.label,
                Format.duration(now.timeIntervalSince(s.startTime)),
                Format.activity(s.lastActivity, now: now, working: s.state == .working) ?? "-",
                s.shortPath,
                s.sessionID ?? "-",
                s.lastPrompt ?? "",
            ]
        }
        printTable([header] + rows)
        print("\n\(sessions.count) session(s). Hooks: \(HookInstaller.currentState())")
    }

    private static func plan(writeTo path: String?) {
        do {
            let plan = try HookInstaller.planInstall()
            describe(plan)
            if let path, let text = plan.newText {
                try text.write(toFile: path, atomically: true, encoding: .utf8)
                print("\nWrote the resulting settings.json to \(path)")
            }
        } catch {
            fputs("error: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }

    private static func apply(_ makePlan: () throws -> HookChangePlan) {
        do {
            let plan = try makePlan()
            describe(plan)
            if plan.isNoOp {
                print("\nNothing to do.")
                return
            }
            try HookInstaller.apply(plan)
            print("\nDone. Hooks: \(HookInstaller.currentState())")
        } catch {
            fputs("error: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }

    private static func describe(_ plan: HookChangePlan) {
        print("settings: \(plan.settingsURL.path)\(plan.originalText == nil ? " (will be created)" : "")")
        if let backup = plan.backupURL { print("backup:   \(backup.path)") }
        if let script = plan.scriptAction { print("script:   \(script)") }
        print("events:   \(plan.events.isEmpty ? "(none)" : plan.events.joined(separator: ", "))")
        if !plan.snippet.isEmpty {
            print("\n\(plan.kind == .install ? "Added" : "Removed"):\n\(plan.snippet)")
        }
    }

    /// Renders the real menu view, filled with live data, offscreen.
    private static func render(into dir: String, demo: Bool) {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        let store = SessionStore()
        if demo {
            store.loadPreview(demoSessions(), hookState: .installed)
        } else {
            store.loadOnce()
        }
        // apply() publishes asynchronously-safe values on this (main) thread already.
        for (name, appearanceName) in [("light", NSAppearance.Name.aqua), ("dark", NSAppearance.Name.darkAqua)] {
            let appearance = NSAppearance(named: appearanceName)!
            let root = MenuContentView(store: store, controller: AppController.shared)
                .background(Color(nsColor: .windowBackgroundColor))
            let hosting = NSHostingView(rootView: root)
            hosting.appearance = appearance
            let size = hosting.fittingSize
            let window = NSWindow(
                contentRect: NSRect(origin: .zero, size: size),
                styleMask: [.borderless], backing: .buffered, defer: false
            )
            window.appearance = appearance
            window.contentView = hosting
            hosting.frame = NSRect(origin: .zero, size: size)
            hosting.layoutSubtreeIfNeeded()
            appearance.performAsCurrentDrawingAppearance {
                guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return }
                hosting.cacheDisplay(in: hosting.bounds, to: rep)
                let path = (dir as NSString).appendingPathComponent("menu-\(name).png")
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                print("wrote \(path)")
            }
        }
        for attention in [false, true] {
            let image = MenuBarIcon.image(count: store.sessions.count, attention: attention)
            let path = (dir as NSString).appendingPathComponent("menubar-\(attention ? "attention" : "normal").png")
            if let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
               let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: path))
                print("wrote \(path)")
            }
        }
    }

    /// Made-up sessions for README screenshots.
    private static func demoSessions() -> [Session] {
        let now = Date()
        func ago(_ seconds: TimeInterval) -> Date { now.addingTimeInterval(-seconds) }
        func session(_ pid: pid_t, _ path: String, _ origin: Origin, app bundleID: String, _ state: SessionState,
                     up: TimeInterval, active: TimeInterval, _ prompt: String?) -> Session {
            // The badge shows the app's icon when that app is installed here.
            let appPath = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)?.path
            return Session(pid: pid, startTime: ago(up), cwd: Paths.home.path + path, origin: origin,
                           sessionID: UUID().uuidString.lowercased(), state: state, stateSource: .hook,
                           lastActivity: ago(active), lastPrompt: prompt, host: SessionHost(appPath: appPath))
        }
        return [
            session(4211, "/code/checkout-service", .iTerm, app: "com.googlecode.iterm2", .needsAttention,
                    up: 4320, active: 4, "Add retry logic to the payment webhook handler"),
            session(3980, "/code/design-system", .zed, app: "dev.zed.Zed", .yourTurn,
                    up: 2280, active: 75, "Rename the Button variants and update the docs"),
            session(5127, "/work/data-pipeline", .terminal, app: "com.apple.Terminal", .working,
                    up: 7500, active: 2, "Why does the nightly job double-count refunds?"),
            session(2045, "/dotfiles", .desktop, app: "com.anthropic.claudefordesktop", .idle,
                    up: 274_000, active: 7300, nil),
        ]
    }

    private static func printTable(_ rows: [[String]]) {
        guard let columns = rows.first?.count else { return }
        let widths = (0..<columns).map { c in min(rows.map { $0[c].count }.max() ?? 0, 60) }
        for row in rows {
            let line = row.enumerated().map { c, cell -> String in
                let clipped = cell.count > 60 ? String(cell.prefix(59)) + "…" : cell
                return c == columns - 1 ? clipped : clipped.padding(toLength: widths[c], withPad: " ", startingAt: 0)
            }
            print(line.joined(separator: "  "))
        }
    }
}
