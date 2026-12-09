import AppKit
import ApplicationServices

/// Brings the app a session runs in to the front: the exact tab in Terminal
/// and iTerm2, the right pane in tmux, the project's window in editors.
enum AppJumper {
    enum Outcome: Equatable {
        /// Jumped to the session's tab, pane or window.
        case exact
        /// Brought the app forward, but couldn't pick the window or tab.
        case appOnly(Limitation?)
        /// Nothing to jump to (SSH, unknown parent, app no longer running).
        case unavailable(String)
    }

    /// Why only the app could be brought forward.
    enum Limitation: Equatable {
        /// macOS hasn't allowed controlling this app (Privacy › Automation).
        case automationDenied(app: String)
        /// Picking an editor window needs Privacy › Accessibility.
        case needsAccessibility(app: String)
        /// The tmux session isn't attached in any terminal.
        case tmuxDetached
    }

    static let desktopBundleID = "com.anthropic.claudefordesktop"
    private static let terminalBundleID = "com.apple.Terminal"
    private static let iTermBundleID = "com.googlecode.iterm2"

    /// The name to show in "Show in …", or nil when there is nowhere to go.
    static func destinationName(for session: Session) -> String? {
        if session.host.tmuxPath != nil, session.host.tty != nil { return "tmux" }
        if let path = session.host.appPath { return displayName(ofApp: path) }
        if session.origin == .desktop { return "Claude" }
        return nil
    }

    /// Jumps to the session. Blocking (AppleScript, tmux): call off the main thread.
    static func jump(to session: Session) -> Outcome {
        if let tmux = session.host.tmuxPath, let tty = session.host.tty {
            return jumpToTmuxPane(tmux: tmux, tty: tty)
        }
        guard let appPath = session.host.appPath ?? desktopAppPath(session) else {
            return .unavailable(session.origin == .ssh
                ? "This session runs over SSH."
                : "Couldn't tell which app this session runs in.")
        }
        return jump(appPath: appPath, tty: session.host.tty, cwd: session.cwd)
    }

    private static func jump(appPath: String, tty: String?, cwd: String) -> Outcome {
        guard let app = runningApp(at: appPath) else {
            return .unavailable("\(displayName(ofApp: appPath)) isn't running.")
        }
        let name = app.localizedName ?? displayName(ofApp: appPath)
        switch app.bundleIdentifier {
        case terminalBundleID?, iTermBundleID?:
            guard let tty else { break }
            let script = app.bundleIdentifier == terminalBundleID
                ? terminalScript(tty: tty) : iTermScript(tty: tty)
            // Activate first: macOS only lets the frontmost app hand over focus,
            // and once the terminal is active, bringing the tab's window to the
            // front also switches to its Space. (Activating *after* the script
            // can land on another window of the app, e.g. a full-screen one.)
            activate(app)
            usleep(250_000)
            switch runAppleScript(script) {
            case .found:
                return .exact
            case .notAuthorized:
                return .appOnly(.automationDenied(app: name))
            case .notFound, .failed:
                return .appOnly(nil)
            }
        default:
            if raiseWindow(of: app, matching: cwd) {
                activate(app)
                return .exact
            }
            activate(app)
            guard AXIsProcessTrusted() else {
                return .appOnly(windowCount(of: app) > 1 ? .needsAccessibility(app: name) : nil)
            }
            // Windows on another Space (or of a hidden app) aren't visible to
            // Accessibility until the app has come forward and the Space switch
            // has finished; keep trying for a moment.
            for _ in 0..<6 {
                usleep(250_000)
                if raiseWindow(of: app, matching: cwd) {
                    activate(app)
                    return .exact
                }
            }
            return .appOnly(nil)
        }
        activate(app)
        return .appOnly(nil)
    }

    // MARK: Apps

    static func displayName(ofApp path: String) -> String {
        ((path as NSString).lastPathComponent as NSString).deletingPathExtension
    }

    /// The app bundle the session runs in, if known (for its icon).
    static func appPath(for session: Session) -> String? {
        session.host.appPath ?? desktopAppPath(session)
    }

    private static func desktopAppPath(_ session: Session) -> String? {
        guard session.origin == .desktop else { return nil }
        return NSRunningApplication.runningApplications(withBundleIdentifier: desktopBundleID)
            .first?.bundleURL?.path
    }

    private static func runningApp(at path: String) -> NSRunningApplication? {
        let wanted = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
        return NSWorkspace.shared.runningApplications.first {
            $0.bundleURL?.standardizedFileURL.resolvingSymlinksInPath() == wanted
        }
    }

    private static func activate(_ app: NSRunningApplication) {
        DispatchQueue.main.async {
            if app.isHidden { app.unhide() }
            // macOS 14+ only lets the frontmost app hand over focus; Claude
            // Sessions is frontmost while its menu is open.
            if #available(macOS 14.0, *) {
                app.activate(from: NSRunningApplication.current, options: [])
            } else {
                app.activate(options: [.activateIgnoringOtherApps])
            }
            // With Accessibility access, this works even when it isn't.
            if AXIsProcessTrusted() {
                AXUIElementSetAttributeValue(
                    AXUIElementCreateApplication(app.processIdentifier),
                    kAXFrontmostAttribute as CFString, kCFBooleanTrue)
            }
        }
    }

    // MARK: Terminal and iTerm2

    private static func terminalScript(tty: String) -> String {
        """
        tell application id "\(terminalBundleID)"
            repeat with w in windows
                repeat with t in tabs of w
                    if tty of t is "\(tty)" then
                        if miniaturized of w then set miniaturized of w to false
                        set selected of t to true
                        set index of w to 1
                        activate
                        return "found"
                    end if
                end repeat
            end repeat
        end tell
        return "not found"
        """
    }

    private static func iTermScript(tty: String) -> String {
        """
        tell application id "\(iTermBundleID)"
            repeat with w in windows
                repeat with t in tabs of w
                    repeat with s in sessions of t
                        if tty of s is "\(tty)" then
                            select w
                            tell t to select
                            tell s to select
                            activate
                            return "found"
                        end if
                    end repeat
                end repeat
            end repeat
        end tell
        return "not found"
        """
    }

    private enum ScriptResult { case found, notFound, notAuthorized, failed }

    /// Runs AppleScript in `osascript` so a permission prompt can't block the app.
    private static func runAppleScript(_ source: String) -> ScriptResult {
        guard let result = run("/usr/bin/osascript", ["-e", source], timeout: 120) else { return .failed }
        if result.status == 0 { return result.output.contains("not found") ? .notFound : .found }
        // -1743: the user (or policy) hasn't allowed controlling that app.
        return result.error.contains("-1743") ? .notAuthorized : .failed
    }

    // MARK: tmux

    private static func jumpToTmuxPane(tmux: String, tty: String) -> Outcome {
        let panes = table(run(tmux, ["list-panes", "-a", "-F", "#{pane_tty}\t#{pane_id}\t#{session_name}"]), columns: 3)
        guard let pane = panes.first(where: { $0[0] == tty }) else {
            return .unavailable("Couldn't find this session's tmux pane.")
        }
        let paneID = pane[1], sessionName = pane[2]

        // Attached clients, most recently active first; prefer one already on this session.
        let format = "#{client_activity}\t#{client_tty}\t#{client_pid}\t#{client_session}"
        var clients = table(run(tmux, ["list-clients", "-F", format]), columns: 4)
        clients.sort { (Int($0[0]) ?? 0) > (Int($1[0]) ?? 0) }
        guard let client = clients.first(where: { $0[3] == sessionName }) ?? clients.first else {
            _ = run(tmux, ["select-window", "-t", paneID])
            _ = run(tmux, ["select-pane", "-t", paneID])
            return .appOnly(.tmuxDetached)
        }
        // With a pane as the target, switch-client also selects its window and pane.
        _ = run(tmux, ["switch-client", "-c", client[1], "-t", paneID])

        // Then bring forward the terminal showing that client. (Start above the
        // client: it is itself a "tmux" process.)
        guard let clientPID = pid_t(client[2]),
              let terminalPID = LibProc.parent(of: clientPID)?.ppid,
              let appPath = ProcessScanner.hostApp(above: terminalPID).host.appPath
        else { return .appOnly(nil) }
        switch jump(appPath: appPath, tty: client[1], cwd: "") {
        case .unavailable: return .exact
        case .appOnly(let limitation) where limitation != nil: return .appOnly(limitation)
        default: return .exact
        }
    }

    /// Tab-separated output as rows with exactly `columns` fields.
    private static func table(_ result: RunResult?, columns: Int) -> [[String]] {
        guard let result, result.status == 0 else { return [] }
        var rows: [[String]] = []
        for line in result.output.split(separator: "\n") {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            if fields.count == columns { rows.append(fields) }
        }
        return rows
    }

    // MARK: Editor windows (Accessibility)

    /// Raises the window whose title names the session's folder (or the
    /// closest parent folder). Needs Accessibility permission.
    private static func raiseWindow(of app: NSRunningApplication, matching cwd: String) -> Bool {
        guard !cwd.isEmpty, AXIsProcessTrusted() else { return false }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement], !windows.isEmpty else { return false }

        // Folder names from the deepest up, stopping at the home folder.
        let home = Paths.home.path
        var folders: [String] = []
        var path = cwd
        while path.count > 1, path != home {
            folders.append((path as NSString).lastPathComponent)
            path = (path as NSString).deletingLastPathComponent
        }
        guard !folders.isEmpty else { return false }

        var best: (window: AXUIElement, rank: Int)?
        for window in windows {
            var titleRef: CFTypeRef?
            AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &titleRef)
            guard let title = titleRef as? String, !title.isEmpty else { continue }
            if let rank = folders.firstIndex(where: { title.containsWord($0) }), rank < (best?.rank ?? .max) {
                best = (window, rank)
            }
        }
        guard let window = best?.window else { return false }
        AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        return AXUIElementPerformAction(window, kAXRaiseAction as CFString) == .success
    }

    /// Normal windows of the app on any Space (no titles, so no permission needed).
    private static func windowCount(of app: NSRunningApplication) -> Int {
        guard let list = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] else { return 0 }
        return list.filter {
            ($0[kCGWindowOwnerPID as String] as? pid_t) == app.processIdentifier
                && ($0[kCGWindowLayer as String] as? Int) == 0
                && (($0[kCGWindowBounds as String] as? [String: CGFloat])?["Height"] ?? 0) > 120
        }.count
    }

    /// Asks macOS to list the app under Privacy › Accessibility (shows the system prompt).
    static func requestAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    // MARK: Processes

    private struct RunResult {
        let status: Int32
        let output: String
        let error: String
    }

    private static func run(_ executable: String, _ arguments: [String], timeout: TimeInterval = 5) -> RunResult? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning && Date() < deadline { usleep(20_000) }
        if process.isRunning { process.terminate(); return nil }
        let output = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let error = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return RunResult(status: process.terminationStatus, output: output, error: error)
    }
}

private extension String {
    /// True when `word` appears with no letter or digit directly before or after it.
    func containsWord(_ word: String) -> Bool {
        var searchRange = startIndex..<endIndex
        while let found = range(of: word, options: [.caseInsensitive], range: searchRange) {
            let before = found.lowerBound == startIndex ? nil : self[index(before: found.lowerBound)]
            let after = found.upperBound == endIndex ? nil : self[found.upperBound]
            let isBoundary: (Character?) -> Bool = { $0.map { !($0.isLetter || $0.isNumber) } ?? true }
            if isBoundary(before) && isBoundary(after) { return true }
            searchRange = found.upperBound..<endIndex
        }
        return false
    }
}
