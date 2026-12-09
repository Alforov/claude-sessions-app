import Darwin
import Foundation

/// A running Claude Code CLI process.
struct ClaudeProcess {
    let pid: pid_t
    let startTime: Date
    let executablePath: String
    let cwd: String?
    let origin: Origin
}

/// Finds Claude Code CLI processes with libproc.
///
/// Each process is classified once (keyed by PID and start time) and the
/// verdict cached, so a steady-state scan costs one `proc_pidinfo` per process
/// of the current user plus a cwd lookup per session.
final class ProcessScanner {
    private struct Key: Hashable {
        let pid: pid_t
        let start: TimeInterval
    }

    private struct Verdict {
        let isSession: Bool
        let path: String
        let origin: Origin
    }

    private var verdicts: [Key: Verdict] = [:]
    private let uid = getuid()

    func scan() -> [ClaudeProcess] {
        var found: [ClaudeProcess] = []
        var seen = Set<Key>()

        for pid in LibProc.pids(ownedBy: uid) {
            guard let info = LibProc.bsdInfo(pid), info.uid == uid else { continue }
            let key = Key(pid: pid, start: info.startTime.timeIntervalSince1970)
            seen.insert(key)

            let verdict: Verdict
            if let cached = verdicts[key] {
                verdict = cached
            } else if let fresh = classify(info) {
                verdict = fresh
                verdicts[key] = fresh
            } else {
                continue
            }
            guard verdict.isSession else { continue }

            found.append(ClaudeProcess(
                pid: pid,
                startTime: info.startTime,
                executablePath: verdict.path,
                cwd: LibProc.cwd(pid),
                origin: verdict.origin
            ))
        }

        verdicts = verdicts.filter { seen.contains($0.key) }
        return found
    }

    // MARK: - Classification

    /// Returns nil when the process is cheaply ruled out by name (not cached:
    /// the check costs nothing). Returns a cached verdict otherwise.
    private func classify(_ info: LibProc.BSDInfo) -> Verdict? {
        let comm = info.comm
        let mightBeClaude = comm == "claude" || Self.looksLikeVersion(comm)
        let mightBeNode = comm == "node" || comm.hasPrefix("node") || comm == "bun"
        guard mightBeClaude || mightBeNode else { return nil }

        let path = LibProc.path(info.pid) ?? ""
        let notSession = Verdict(isSession: false, path: path, origin: .other)

        // The Claude desktop app itself and its Electron helpers. (Its bundled
        // CLI lives in ".../claude.app/" in lowercase and is handled below.)
        if path.contains("/Claude.app/Contents/") { return notSession }

        let base = (path as NSString).lastPathComponent
        let args = LibProc.arguments(info.pid)

        let isNative = base == "claude"
            || comm == "claude"
            || path.contains("/claude/versions/")
        if isNative {
            guard !Self.isNonSessionInvocation(args, commandIndex: 0) else { return notSession }
            // Claude Code runs its built-in tools (ripgrep, ugrep, bfs…) by
            // starting its own binary under another argv[0], e.g. "rg".
            let argv0 = args.first.map { ($0 as NSString).lastPathComponent } ?? ""
            let looksLikeCLI = argv0.isEmpty || argv0.hasPrefix("claude") || argv0 == base
                || Self.looksLikeVersion(argv0)
            if !looksLikeCLI && Self.isClaudeBinary(info.ppid) { return notSession }
            return Verdict(isSession: true, path: path, origin: Self.origin(of: info, path: path))
        }

        // Node-based installs (npm, npx, a local install, the Agent SDK).
        guard let scriptIndex = args.firstIndex(where: Self.isClaudeCodeScript) else {
            // process.title = "claude" rewrites argv[0].
            if let first = args.first, (first as NSString).lastPathComponent == "claude",
               !Self.isNonSessionInvocation(args, commandIndex: 0) {
                return Verdict(isSession: true, path: path, origin: Self.origin(of: info, path: path))
            }
            return notSession
        }
        // npx/npm wrappers launch the real CLI as a child; count only the child.
        if args.prefix(scriptIndex).contains(where: Self.isPackageRunner) { return notSession }
        guard !Self.isNonSessionInvocation(args, commandIndex: scriptIndex) else { return notSession }
        return Verdict(isSession: true, path: path, origin: Self.origin(of: info, path: path))
    }

    private static func isClaudeBinary(_ pid: pid_t) -> Bool {
        guard pid > 1, let parent = LibProc.parent(of: pid) else { return false }
        if parent.comm == "claude" || looksLikeVersion(parent.comm) { return true }
        let path = LibProc.path(pid) ?? ""
        return (path as NSString).lastPathComponent == "claude" || path.contains("/claude/versions/")
    }

    private static func looksLikeVersion(_ s: String) -> Bool {
        // The native installer names the binary after its version, e.g. "2.1.340".
        guard let first = s.first, first.isASCII, first.isNumber else { return false }
        return s.contains(".") && s.allSatisfy { ($0.isASCII && $0.isNumber) || $0 == "." }
    }

    private static func isClaudeCodeScript(_ arg: String) -> Bool {
        arg.contains("/@anthropic-ai/claude-code/")
            || arg.hasSuffix("claude-code/cli.js")
            || arg.contains("/@anthropic-ai/claude-agent-sdk/cli")
    }

    private static func isPackageRunner(_ arg: String) -> Bool {
        let base = (arg as NSString).lastPathComponent
        return ["npx", "npm", "npx-cli.js", "npm-cli.js", "pnpm", "pnpx", "yarn", "bunx"].contains(base)
    }

    /// `claude mcp serve`, `claude doctor`, the Chrome native-messaging host…
    /// run the same binary but are not sessions.
    private static let nonSessionCommands: Set<String> = [
        "mcp", "doctor", "update", "upgrade", "install", "config", "migrate-installer",
        "setup-token", "plugin", "plugins", "auth", "daemon",
        "--version", "-v", "--help", "-h", "--chrome-native-host",
    ]

    private static func isNonSessionInvocation(_ args: [String], commandIndex: Int) -> Bool {
        if args.contains("--chrome-native-host") { return true }
        let next = commandIndex + 1
        guard next < args.count else { return false }
        return nonSessionCommands.contains(args[next])
    }

    // MARK: - Origin

    private static let appOrigins: [(marker: String, origin: Origin)] = [
        ("/Claude.app/", .desktop),
        ("/Terminal.app/", .terminal),
        ("/iTerm.app/", .iTerm),
        ("/iTerm2.app/", .iTerm),
        ("/Ghostty.app/", .ghostty),
        ("/Warp.app/", .warp),
        ("/WarpPreview.app/", .warp),
        ("/Zed.app/", .zed),
        ("/Zed Preview.app/", .zed),
        ("/Zed Nightly.app/", .zed),
        ("/Visual Studio Code.app/", .vsCode),
        ("/Visual Studio Code - Insiders.app/", .vsCode),
        ("/VSCodium.app/", .vsCode),
        ("/Cursor.app/", .cursor),
        ("/Windsurf.app/", .windsurf),
        ("/kitty.app/", .kitty),
        ("/WezTerm.app/", .wezTerm),
        ("/Alacritty.app/", .alacritty),
    ]

    private static let jetBrainsApps = [
        "IntelliJ IDEA", "PyCharm", "WebStorm", "GoLand", "PhpStorm", "RubyMine", "CLion",
        "RustRover", "DataGrip", "DataSpell", "Rider", "Android Studio", "Aqua", "Fleet",
    ]

    /// Walks up the parent chain to the first process that identifies the app
    /// the session was started from.
    private static func origin(of info: LibProc.BSDInfo, path: String) -> Origin {
        // The desktop app runs its own copy of the CLI.
        if path.contains("/Application Support/Claude/claude-code") { return .desktop }

        var pid = info.ppid
        for _ in 0..<40 where pid > 1 {
            guard let ancestor = LibProc.parent(of: pid) else { break }
            if let origin = match(path: LibProc.path(pid) ?? "", comm: ancestor.comm) { return origin }
            pid = ancestor.ppid
        }
        return .other
    }

    private static func match(path: String, comm: String) -> Origin? {
        for entry in appOrigins where path.contains(entry.marker) { return entry.origin }
        if path.contains(".app/Contents/"),
           let bundle = path.components(separatedBy: "/").first(where: { $0.hasSuffix(".app") }),
           jetBrainsApps.contains(where: { bundle.hasPrefix($0) }) {
            return .jetBrains
        }
        switch comm {
        case "tmux": return .tmux
        case "sshd", "sshd-session": return .ssh
        default: return nil
        }
    }
}
