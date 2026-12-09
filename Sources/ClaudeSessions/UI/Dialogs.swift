import AppKit

enum SessionActions {
    /// Brings the app the session runs in to the front (its tab or window if possible).
    static func show(_ session: Session) {
        MenuPopover.close()
        DispatchQueue.global(qos: .userInitiated).async {
            let outcome = AppJumper.jump(to: session)
            DispatchQueue.main.async { AppController.shared.noteJump(outcome) }
        }
    }

    /// Asks for confirmation, then stops the session and everything it started.
    static func terminate(_ session: Session) {
        MenuPopover.close()
        // Let the menu close before the modal dialog appears.
        DispatchQueue.main.async {
            let store = SessionStore.shared
            guard let plan = SessionTerminator.plan(for: session) else {
                store.refreshSoon()
                return
            }
            guard TerminateDialog.confirm(plan) else { return }
            DispatchQueue.global(qos: .userInitiated).async {
                let outcome = SessionTerminator.execute(plan)
                DispatchQueue.main.async {
                    store.refreshSoon()
                    if !outcome.survivors.isEmpty { TerminateDialog.reportSurvivors(outcome) }
                }
            }
        }
    }

    static func openInFinder(_ session: Session) {
        NSWorkspace.shared.open(URL(fileURLWithPath: session.cwd, isDirectory: true))
    }

    static func openInTerminal(_ session: Session) {
        let folder = URL(fileURLWithPath: session.cwd, isDirectory: true)
        guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else {
            NSWorkspace.shared.open(folder)
            return
        }
        NSWorkspace.shared.open([folder], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
    }

    static func copySessionID(_ session: Session) {
        guard let id = session.sessionID else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(id, forType: .string)
    }
}

enum SystemSettings {
    static func openAutomation() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
            NSWorkspace.shared.open(url)
        }
    }

    static func openNotifications() {
        var url = "x-apple.systempreferences:com.apple.preference.notifications"
        if let id = Bundle.main.bundleIdentifier { url += "?id=\(id)" }
        if let target = URL(string: url) { NSWorkspace.shared.open(target) }
    }
}

enum AboutPanel {
    static func show() {
        MenuPopover.close()
        activateApp()
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        let credits = NSAttributedString(
            string: "Shows every Claude Code session running on this Mac.\n"
                + "Everything stays local: no network access, no analytics.",
            attributes: [
                .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
                .foregroundColor: NSColor.secondaryLabelColor,
                .paragraphStyle: paragraph,
            ]
        )
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "Claude Sessions",
            .credits: credits,
        ])
    }
}

func activateApp() {
    if #available(macOS 14.0, *) {
        NSApp.activate()
    } else {
        NSApp.activate(ignoringOtherApps: true)
    }
}

/// Confirmation and result dialogs for installing and removing hooks.
enum HookDialogs {
    static func install(store: SessionStore) {
        // Let the menu close before the modal dialog appears.
        MenuPopover.close()
        DispatchQueue.main.async { runInstall(store: store) }
    }

    static func uninstall(store: SessionStore) {
        MenuPopover.close()
        DispatchQueue.main.async { runUninstall(store: store) }
    }

    private static func runInstall(store: SessionStore) {
        do {
            let plan = try HookInstaller.planInstall()
            if plan.isNoOp {
                inform("Hooks are already installed", "Nothing to change.")
                return
            }
            guard confirm(
                title: "Install Claude Code hooks?",
                summary: installSummary(plan),
                detail: plan.snippet.isEmpty ? nil : plan.snippet,
                button: "Install"
            ) else { return }
            try HookInstaller.apply(plan)
            var message = "Claude Code sessions report exact status from their next prompt. "
                + "Running sessions normally pick up the hooks within a few seconds; restart any that still show an estimated status."
            if let backup = plan.backupURL {
                message += "\n\nYour previous settings were backed up to \(Paths.abbreviate(backup.path))."
            }
            inform("Hooks installed", message)
        } catch {
            fail(error)
        }
        store.refreshSoon()
    }

    private static func runUninstall(store: SessionStore) {
        do {
            let plan = try HookInstaller.planUninstall()
            if plan.isNoOp {
                inform("No hooks to remove", "Claude Sessions has no entries in settings.json.")
                return
            }
            var lines: [String] = []
            if let backup = plan.backupURL {
                lines.append("• Back up \(Paths.abbreviate(plan.settingsURL.path)) to \(Paths.abbreviate(backup.path))")
            }
            if !plan.events.isEmpty {
                lines.append("• Remove the Claude Sessions entry from: \(plan.events.joined(separator: ", "))")
            }
            if let script = plan.scriptAction { lines.append("• \(script)") }
            lines.append("• Delete the session state files in \(Paths.abbreviate(Paths.statusDir.path))")
            lines.append("\nNothing else in settings.json is changed.")
            guard confirm(
                title: "Uninstall Claude Code hooks?",
                summary: lines.joined(separator: "\n"),
                detail: plan.snippet.isEmpty ? nil : plan.snippet,
                button: "Uninstall"
            ) else { return }
            try HookInstaller.apply(plan)
            var message = "Sessions no longer report their status; Claude Sessions goes back to estimating it from activity."
            if let backup = plan.backupURL {
                message += "\n\nYour previous settings were backed up to \(Paths.abbreviate(backup.path))."
            }
            inform("Hooks removed", message)
        } catch {
            fail(error)
        }
        store.refreshSoon()
    }

    private static func installSummary(_ plan: HookChangePlan) -> String {
        var lines: [String] = []
        let settings = Paths.abbreviate(plan.settingsURL.path)
        if let backup = plan.backupURL {
            lines.append("• Back up \(settings) to \(Paths.abbreviate(backup.path))")
        }
        if let script = plan.scriptAction { lines.append("• \(script)") }
        if !plan.events.isEmpty {
            let verb = plan.originalText == nil ? "Create \(settings) with" : "Append to \(settings)"
            lines.append("• \(verb) one hook entry for each of: \(plan.events.joined(separator: ", "))")
            lines.append("\nExisting settings and hooks are not removed or reordered. Exactly this is added:")
        }
        return lines.joined(separator: "\n")
    }

    private static func confirm(title: String, summary: String, detail: String?, button: String) -> Bool {
        activateApp()
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = title
        alert.informativeText = summary
        if let detail { alert.accessoryView = codeView(detail) }
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    private static func inform(_ title: String, _ message: String) {
        activateApp()
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.runModal()
    }

    private static func fail(_ error: Error) {
        activateApp()
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Couldn't update hooks"
        alert.informativeText = error.localizedDescription
        alert.runModal()
    }

    /// A read-only, non-wrapping monospaced text box that scrolls both ways.
    /// Not selectable: NSAlert focuses a selectable text view and AppKit then
    /// scrolls it to the middle, hiding the start of the JSON.
    private static func codeView(_ text: String) -> NSScrollView {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 520, height: 230))
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.borderType = .bezelBorder
        let textView = NSTextView(frame: NSRect(origin: .zero, size: scroll.contentSize))
        textView.isEditable = false
        textView.isSelectable = false
        textView.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        textView.textContainerInset = NSSize(width: 6, height: 6)
        textView.minSize = NSSize(width: 0, height: scroll.contentSize.height)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = true
        textView.autoresizingMask = [.width, .height]
        textView.textContainer?.widthTracksTextView = false
        textView.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.string = text
        scroll.documentView = textView
        return scroll
    }
}

enum TerminateDialog {
    static func confirm(_ plan: SessionTerminator.Plan) -> Bool {
        let session = plan.session
        activateApp()
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Terminate the “\(session.projectName)” session?"

        var where_ = "running in \(session.origin.label)"
        if session.origin == .other { where_ = "running" }
        var lines = ["Stops Claude Code (PID \(plan.root.pid)) \(where_) in \(session.shortPath)"]
        if plan.descendants.isEmpty {
            lines[0] += "."
        } else {
            let count = plan.descendants.count
            lines[0] += " and the \(count == 1 ? "process" : "\(count) processes") it started:"
            let shown = plan.descendants.prefix(8)
            lines += shown.map { "  • \($0.name) (PID \($0.pid))" }
            if count > shown.count { lines.append("  • and \(count - shown.count) more") }
        }
        if let id = session.sessionID, session.lastPrompt != nil {
            lines.append("\nThe conversation is kept. To continue it later, run this in \(session.shortPath):\nclaude --resume \(id)")
        }
        alert.informativeText = lines.joined(separator: "\n")

        let terminate = alert.addButton(withTitle: "Terminate")
        let cancel = alert.addButton(withTitle: "Cancel")
        if #available(macOS 11.0, *) { terminate.hasDestructiveAction = true }
        // Return cancels; terminating takes a deliberate click.
        terminate.keyEquivalent = ""
        cancel.keyEquivalent = "\r"
        return alert.runModal() == .alertFirstButtonReturn
    }

    static func reportSurvivors(_ outcome: SessionTerminator.Outcome) {
        activateApp()
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Some processes are still running"
        let list = outcome.survivors.prefix(8).map { "  • \($0.name) (PID \($0.pid))" }.joined(separator: "\n")
        alert.informativeText = "Stopped \(outcome.stopped). These didn't stop, probably because they run as another user (e.g. via sudo):\n\(list)"
        alert.runModal()
    }
}
