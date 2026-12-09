import AppKit

enum SessionActions {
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
    static func openNotifications() {
        var url = "x-apple.systempreferences:com.apple.preference.notifications"
        if let id = Bundle.main.bundleIdentifier { url += "?id=\(id)" }
        if let target = URL(string: url) { NSWorkspace.shared.open(target) }
    }
}

enum AboutPanel {
    static func show() {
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
        // Let the menu window close before the modal dialog appears.
        DispatchQueue.main.async { runInstall(store: store) }
    }

    static func uninstall(store: SessionStore) {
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
