import Foundation

enum HookInstallState: Equatable {
    case notInstalled
    case installed
    /// Some of our entries, or the script, are missing.
    case partial
    /// Installed, but the script differs from the one in this version of the app.
    case outdated
    /// settings.json exists but can't be parsed; we won't touch it.
    case unreadable(String)

    var isInstalled: Bool { self == .installed }
    var hasAnything: Bool { self == .installed || self == .partial || self == .outdated }
}

/// A computed change to ~/.claude/settings.json and the hook script, shown to
/// the user before anything is written.
struct HookChangePlan {
    enum Kind { case install, uninstall }

    let kind: Kind
    /// settings.json with symlinks resolved (we write to the real file).
    let settingsURL: URL
    /// nil when settings.json doesn't exist yet.
    let originalText: String?
    /// nil when settings.json doesn't need to change.
    let newText: String?
    /// Events that gain (install) or lose (uninstall) an entry.
    let events: [String]
    /// The exact JSON added or removed.
    let snippet: String
    let backupURL: URL?
    /// What happens to the script file, if anything.
    let scriptAction: String?

    var isNoOp: Bool { newText == nil && scriptAction == nil }
}

enum HookInstallerError: LocalizedError {
    case unreadableSettings(String)
    case unexpectedShape(String)
    case missingBundledScript
    case settingsChangedMeanwhile

    var errorDescription: String? {
        switch self {
        case .unreadableSettings(let detail):
            return "~/.claude/settings.json isn't valid JSON, so it was left untouched. Fix it and try again.\n\n\(detail)"
        case .unexpectedShape(let detail):
            return "~/.claude/settings.json has an unexpected structure, so it was left untouched: \(detail)"
        case .missingBundledScript:
            return "The hook script is missing from the app bundle. Rebuild the app."
        case .settingsChangedMeanwhile:
            return "~/.claude/settings.json changed while the dialog was open. Nothing was written; please try again."
        }
    }
}

/// Merges our hook entries into ~/.claude/settings.json and removes them again.
/// Existing settings and hooks are never removed or reordered: our entries are
/// appended, and the file is re-serialized in its original key order and
/// indentation.
enum HookInstaller {
    static let events: [(name: String, matcher: String?)] = [
        ("SessionStart", nil),
        ("UserPromptSubmit", nil),
        ("PreToolUse", "*"),
        ("Notification", nil),
        ("Stop", nil),
        ("SessionEnd", nil),
    ]

    // MARK: - State

    private static let stateLock = NSLock()
    private static var stateCache: (key: String, state: HookInstallState)?

    /// Cheap enough to call on every refresh: re-evaluated only when
    /// settings.json or the installed script changes.
    static func currentState() -> HookInstallState {
        let key = [Paths.settingsFile.resolvingSymlinksInPath().path, Paths.installedHookScript.path]
            .map(fileSignature)
            .joined(separator: "|")
        stateLock.lock()
        defer { stateLock.unlock() }
        if let cached = stateCache, cached.key == key { return cached.state }
        let state = evaluateState()
        stateCache = (key, state)
        return state
    }

    private static func fileSignature(_ path: String) -> String {
        var st = stat()
        guard stat(path, &st) == 0 else { return "-" }
        return "\(st.st_size):\(st.st_mtimespec.tv_sec):\(st.st_mtimespec.tv_nsec)"
    }

    private static func evaluateState() -> HookInstallState {
        let document: SettingsDocument
        do {
            document = try readSettings()
        } catch {
            return .unreadable(error.localizedDescription)
        }
        let hooks = document.root["hooks"]
        let installedEvents = events.filter { event in
            guard case .array(let groups)? = hooks?[event.name] else { return false }
            return groups.contains(where: groupContainsOurHook)
        }.count
        let scriptExists = FileManager.default.fileExists(atPath: Paths.installedHookScript.path)

        if installedEvents == 0 && !scriptExists { return .notInstalled }
        guard installedEvents == events.count, scriptExists else { return .partial }
        return scriptIsCurrent() ? .installed : .outdated
    }

    private static func scriptIsCurrent() -> Bool {
        guard let bundled = Paths.bundledHookScript,
              let expected = FileManager.default.contents(atPath: bundled.path),
              let actual = FileManager.default.contents(atPath: Paths.installedHookScript.path)
        else { return false }
        return expected == actual
    }

    // MARK: - Planning

    static func planInstall(now: Date = Date()) throws -> HookChangePlan {
        let document = try readSettings()
        guard case .object(var rootMembers) = document.root else {
            throw HookInstallerError.unexpectedShape("the top level is not an object")
        }

        let hooksIndex = rootMembers.firstIndex { $0.key == "hooks" }
        var hookMembers: [JSONMember] = []
        if let hooksIndex {
            guard case .object(let members) = rootMembers[hooksIndex].value else {
                throw HookInstallerError.unexpectedShape("\"hooks\" is not an object")
            }
            hookMembers = members
        }

        var added: [JSONMember] = []
        for event in events {
            let group = makeGroup(matcher: event.matcher)
            if let index = hookMembers.firstIndex(where: { $0.key == event.name }) {
                guard case .array(var groups) = hookMembers[index].value else {
                    throw HookInstallerError.unexpectedShape("\"hooks.\(event.name)\" is not a list")
                }
                if groups.contains(where: groupContainsOurHook) { continue }
                groups.append(group)
                hookMembers[index].value = .array(groups)
            } else {
                hookMembers.append(JSONMember(event.name, .array([group])))
            }
            added.append(JSONMember(event.name, .array([group])))
        }

        if let hooksIndex {
            rootMembers[hooksIndex].value = .object(hookMembers)
        } else if !added.isEmpty {
            rootMembers.append(JSONMember("hooks", .object(hookMembers)))
        }

        let newText = added.isEmpty ? nil : document.render(.object(rootMembers))
        return HookChangePlan(
            kind: .install,
            settingsURL: document.url,
            originalText: document.text,
            newText: newText,
            events: added.map(\.key),
            snippet: added.isEmpty ? "" : OrderedJSON.serialize(.object([JSONMember("hooks", .object(added))])),
            backupURL: (newText != nil && document.text != nil) ? backupURL(for: document.url, now: now) : nil,
            scriptAction: scriptInstallAction()
        )
    }

    static func planUninstall(now: Date = Date()) throws -> HookChangePlan {
        let document = try readSettings()
        guard case .object(var rootMembers) = document.root else {
            throw HookInstallerError.unexpectedShape("the top level is not an object")
        }

        var removed: [JSONMember] = []
        if let hooksIndex = rootMembers.firstIndex(where: { $0.key == "hooks" }),
           case .object(var hookMembers) = rootMembers[hooksIndex].value {
            var eventIndex = 0
            while eventIndex < hookMembers.count {
                guard case .array(let groups) = hookMembers[eventIndex].value else { eventIndex += 1; continue }
                var kept: [JSONValue] = []
                var dropped: [JSONValue] = []
                for group in groups {
                    let (remaining, ours) = removingOurHooks(from: group)
                    if !ours.isEmpty { dropped.append(contentsOf: ours) }
                    if let remaining { kept.append(remaining) }
                }
                if dropped.isEmpty { eventIndex += 1; continue }
                removed.append(JSONMember(hookMembers[eventIndex].key, .array(dropped)))
                if kept.isEmpty {
                    hookMembers.remove(at: eventIndex) // the event only held our entry
                } else {
                    hookMembers[eventIndex].value = .array(kept)
                    eventIndex += 1
                }
            }
            if !removed.isEmpty {
                if hookMembers.isEmpty {
                    rootMembers.remove(at: hooksIndex)
                } else {
                    rootMembers[hooksIndex].value = .object(hookMembers)
                }
            }
        }

        let scriptExists = FileManager.default.fileExists(atPath: Paths.installedHookScript.path)
        let newText = removed.isEmpty ? nil : document.render(.object(rootMembers))
        return HookChangePlan(
            kind: .uninstall,
            settingsURL: document.url,
            originalText: document.text,
            newText: newText,
            events: removed.map(\.key),
            snippet: removed.isEmpty ? "" : OrderedJSON.serialize(.object([JSONMember("hooks", .object(removed))])),
            backupURL: newText != nil ? backupURL(for: document.url, now: now) : nil,
            scriptAction: scriptExists ? "Delete \(Paths.abbreviate(Paths.installedHookScript.path))" : nil
        )
    }

    // MARK: - Applying

    static func apply(_ plan: HookChangePlan) throws {
        let fm = FileManager.default

        // Never overwrite edits made after the plan was shown.
        if plan.newText != nil {
            let current = fm.contents(atPath: plan.settingsURL.path).map { String(decoding: $0, as: UTF8.self) }
            guard current == plan.originalText else { throw HookInstallerError.settingsChangedMeanwhile }
        }

        // 1. Back up settings.json before anything else.
        if let backup = plan.backupURL, fm.fileExists(atPath: plan.settingsURL.path) {
            try fm.copyItem(at: plan.settingsURL, to: backup)
        }

        // 2. The script.
        if plan.kind == .install, plan.scriptAction != nil {
            guard let bundled = Paths.bundledHookScript,
                  let script = fm.contents(atPath: bundled.path)
            else { throw HookInstallerError.missingBundledScript }
            try fm.createDirectory(at: Paths.hooksDir, withIntermediateDirectories: true)
            try script.write(to: Paths.installedHookScript, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: Paths.installedHookScript.path)
        }
        if plan.kind == .install {
            try fm.createDirectory(at: Paths.statusDir, withIntermediateDirectories: true)
        }

        // 3. settings.json, atomically, keeping its permissions.
        if let newText = plan.newText {
            _ = try OrderedJSON.parse(newText) // never write something we can't read back
            let permissions = (try? fm.attributesOfItem(atPath: plan.settingsURL.path))?[.posixPermissions]
            try fm.createDirectory(at: plan.settingsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(newText.utf8).write(to: plan.settingsURL, options: .atomic)
            if let permissions {
                try? fm.setAttributes([.posixPermissions: permissions], ofItemAtPath: plan.settingsURL.path)
            }
        }

        // 4. Uninstall: our script and our state files.
        if plan.kind == .uninstall {
            try? fm.removeItem(at: Paths.installedHookScript)
            rmdir(Paths.hooksDir.path) // only if nothing else is in it
            let statusDir = Paths.statusDir
            if let names = try? fm.contentsOfDirectory(atPath: statusDir.path) {
                for name in names where name.hasSuffix(".json") || name.hasSuffix(".tmp") {
                    try? fm.removeItem(at: statusDir.appendingPathComponent(name))
                }
            }
            rmdir(statusDir.path) // only if now empty
        }

        stateLock.lock()
        stateCache = nil
        stateLock.unlock()
    }

    // MARK: - Helpers

    private struct SettingsDocument {
        let url: URL
        let text: String?
        let root: JSONValue
        let indent: String
        let trailingNewline: Bool

        func render(_ value: JSONValue) -> String {
            OrderedJSON.serialize(value, indent: indent) + (trailingNewline ? "\n" : "")
        }
    }

    private static func readSettings() throws -> SettingsDocument {
        let url = Paths.settingsFile.resolvingSymlinksInPath()
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else {
            return SettingsDocument(url: url, text: nil, root: .object([]), indent: "  ", trailingNewline: true)
        }
        guard let data = fm.contents(atPath: url.path) else {
            throw HookInstallerError.unreadableSettings("The file can't be read.")
        }
        let text = String(decoding: data, as: UTF8.self)
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return SettingsDocument(url: url, text: text, root: .object([]), indent: "  ", trailingNewline: true)
        }
        let root: JSONValue
        do {
            root = try OrderedJSON.parse(text)
        } catch {
            throw HookInstallerError.unreadableSettings(error.localizedDescription)
        }
        return SettingsDocument(
            url: url,
            text: text,
            root: root,
            indent: OrderedJSON.detectIndent(in: text),
            trailingNewline: text.hasSuffix("\n")
        )
    }

    private static func makeGroup(matcher: String?) -> JSONValue {
        var members: [JSONMember] = []
        if let matcher { members.append(JSONMember("matcher", .string(matcher))) }
        members.append(JSONMember("hooks", .array([
            .object([
                JSONMember("type", .string("command")),
                JSONMember("command", .string(Paths.hookCommand)),
                JSONMember("timeout", .number("5")),
            ]),
        ])))
        return .object(members)
    }

    private static func isOurHook(_ hook: JSONValue) -> Bool {
        hook["command"]?.stringValue?.contains(Paths.hookScriptName) == true
    }

    private static func groupContainsOurHook(_ group: JSONValue) -> Bool {
        guard case .array(let hooks)? = group["hooks"] else { return false }
        return hooks.contains(where: isOurHook)
    }

    /// Splits a matcher group into what stays (nil if nothing) and our entries.
    private static func removingOurHooks(from group: JSONValue) -> (remaining: JSONValue?, ours: [JSONValue]) {
        guard case .object(var members) = group,
              let index = members.firstIndex(where: { $0.key == "hooks" }),
              case .array(let hooks) = members[index].value
        else { return (group, []) }
        let ours = hooks.filter(isOurHook)
        guard !ours.isEmpty else { return (group, []) }
        let kept = hooks.filter { !isOurHook($0) }
        if kept.isEmpty { return (nil, [group]) }
        members[index].value = .array(kept)
        var removedGroup = members
        removedGroup[index].value = .array(ours)
        return (.object(members), [.object(removedGroup)])
    }

    private static func scriptInstallAction() -> String? {
        let path = Paths.abbreviate(Paths.installedHookScript.path)
        if !FileManager.default.fileExists(atPath: Paths.installedHookScript.path) {
            return "Copy the hook script to \(path)"
        }
        return scriptIsCurrent() ? nil : "Update the hook script at \(path)"
    }

    private static func backupURL(for settings: URL, now: Date) -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let base = settings.lastPathComponent + ".claude-sessions-backup-" + formatter.string(from: now)
        let dir = settings.deletingLastPathComponent()
        var candidate = dir.appendingPathComponent(base)
        var counter = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = dir.appendingPathComponent("\(base)-\(counter)")
            counter += 1
        }
        return candidate
    }
}
