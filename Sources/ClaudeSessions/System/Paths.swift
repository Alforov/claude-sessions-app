import Foundation

/// Every file location the app touches. Nothing here is user-specific.
enum Paths {
    static let hookScriptName = "claude-sessions-hook.sh"

    /// $HOME when set (as Claude Code itself resolves it), otherwise the
    /// account's home folder.
    static var home: URL {
        if let env = ProcessInfo.processInfo.environment["HOME"], env.hasPrefix("/") {
            return URL(fileURLWithPath: env, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }
    static var claudeDir: URL { home.appendingPathComponent(".claude", isDirectory: true) }
    static var settingsFile: URL { claudeDir.appendingPathComponent("settings.json") }
    static var hooksDir: URL { claudeDir.appendingPathComponent("hooks", isDirectory: true) }
    static var installedHookScript: URL { hooksDir.appendingPathComponent(hookScriptName) }
    static var statusDir: URL { claudeDir.appendingPathComponent("session-status", isDirectory: true) }
    static var projectsDir: URL { claudeDir.appendingPathComponent("projects", isDirectory: true) }
    /// Claude Code's own per-process registry (`<pid>.json`), present in recent versions.
    static var registryDir: URL { claudeDir.appendingPathComponent("sessions", isDirectory: true) }

    /// The command written into settings.json. `~` keeps the file free of
    /// usernames; Claude Code runs hook commands through a shell.
    static let hookCommand = "~/.claude/hooks/\(hookScriptName)"

    /// The hook script shipped inside the app bundle (or the source tree when
    /// running from `swift run`).
    static var bundledHookScript: URL? {
        if let url = Bundle.main.url(forResource: "claude-sessions-hook", withExtension: "sh") {
            return url
        }
        // Development fallback: <repo>/.build/<config>/ClaudeSessions → <repo>/Resources
        var dir = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        for _ in 0..<5 {
            dir.deleteLastPathComponent()
            let candidate = dir.appendingPathComponent("Resources/\(hookScriptName)")
            if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
        }
        return nil
    }

    /// `/Users/me/dev/x` → `~/dev/x`
    static func abbreviate(_ path: String) -> String {
        let homePath = home.path
        if path == homePath { return "~" }
        if path.hasPrefix(homePath + "/") { return "~" + path.dropFirst(homePath.count) }
        return path
    }

    /// Claude Code's project folder name for a working directory: every UTF-16
    /// unit other than an ASCII letter or digit becomes "-" (as JavaScript's
    /// `replace(/[^a-zA-Z0-9]/g, "-")` does).
    static func encodedProjectName(for cwd: String) -> String {
        var result = ""
        result.reserveCapacity(cwd.utf16.count)
        for unit in cwd.utf16 {
            let isAlnum = (unit >= 48 && unit <= 57) || (unit >= 65 && unit <= 90) || (unit >= 97 && unit <= 122)
            result.append(isAlnum ? Character(Unicode.Scalar(UInt8(unit))) : "-")
        }
        return result
    }
}
