import Darwin
import Foundation

/// What the tail of a session transcript says.
struct TranscriptSnapshot {
    enum EntryKind {
        case userPrompt
        case toolResult
        /// The user pressed Esc or rejected a tool: the turn ended without a Stop hook.
        case interrupt
        case assistantText
        case assistantToolUse
    }

    struct Entry {
        let kind: EntryKind
        let date: Date?
    }

    let modified: Date
    let lastPrompt: String?
    /// The newest user/assistant message.
    let lastEntry: Entry?
}

/// Finds a session's transcript in `~/.claude/projects/<encoded cwd>/` and
/// reads only the end of it.
final class TranscriptReader {
    private struct CacheEntry {
        let size: Int64
        let mtime: timespec
        let snapshot: TranscriptSnapshot
    }

    private var cache: [String: CacheEntry] = [:]
    private static let smallTail = 64 * 1024
    private static let largeTail = 512 * 1024

    /// The transcript for `sessionID` when known, otherwise the newest one in
    /// the project folder.
    func transcriptPath(cwd: String, sessionID: String?) -> (path: String, exact: Bool)? {
        guard let dir = projectDirectory(for: cwd) else { return nil }
        if let sessionID {
            let exact = (dir as NSString).appendingPathComponent("\(sessionID).jsonl")
            if access(exact, F_OK) == 0 { return (exact, true) }
        }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return nil }
        var newest: (path: String, mtime: Int) = ("", -1)
        for name in names where name.hasSuffix(".jsonl") {
            let path = (dir as NSString).appendingPathComponent(name)
            var st = stat()
            guard stat(path, &st) == 0 else { continue }
            if st.st_mtimespec.tv_sec > newest.mtime { newest = (path, st.st_mtimespec.tv_sec) }
        }
        return newest.mtime >= 0 ? (newest.path, false) : nil
    }

    func snapshot(atPath path: String) -> TranscriptSnapshot? {
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        if let cached = cache[path], cached.size == st.st_size,
           cached.mtime.tv_sec == st.st_mtimespec.tv_sec,
           cached.mtime.tv_nsec == st.st_mtimespec.tv_nsec {
            return cached.snapshot
        }

        let modified = Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec)
            + TimeInterval(st.st_mtimespec.tv_nsec) / 1_000_000_000)
        var result = Self.readTail(path: path, size: st.st_size, maxBytes: Self.smallTail)
        if result.prompt == nil, st.st_size > Int64(Self.smallTail) {
            result = Self.readTail(path: path, size: st.st_size, maxBytes: Self.largeTail)
        }
        let snapshot = TranscriptSnapshot(modified: modified, lastPrompt: result.prompt, lastEntry: result.entry)
        cache[path] = CacheEntry(size: st.st_size, mtime: st.st_mtimespec, snapshot: snapshot)
        return snapshot
    }

    func prune(keeping paths: Set<String>) {
        cache = cache.filter { paths.contains($0.key) }
    }

    // MARK: - Project folder

    private func projectDirectory(for cwd: String) -> String? {
        let root = Paths.projectsDir.path
        let encoded = Paths.encodedProjectName(for: cwd)
        let direct = (root as NSString).appendingPathComponent(encoded)
        if access(direct, F_OK) == 0 { return direct }
        // Claude Code shortens very long names and appends a hash.
        guard encoded.count > 200 else { return nil }
        let prefix = String(encoded.prefix(200))
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: root),
              let match = names.first(where: { $0.hasPrefix(prefix) })
        else { return nil }
        return (root as NSString).appendingPathComponent(match)
    }

    // MARK: - Tail parsing

    private static func readTail(path: String, size: Int64, maxBytes: Int) -> (prompt: String?, entry: TranscriptSnapshot.Entry?) {
        guard let handle = FileHandle(forReadingAtPath: path) else { return (nil, nil) }
        defer { try? handle.close() }
        let offset = max(0, size - Int64(maxBytes))
        do {
            try handle.seek(toOffset: UInt64(offset))
        } catch {
            return (nil, nil)
        }
        let data = handle.readDataToEndOfFile()
        guard !data.isEmpty else { return (nil, nil) }

        var lines = data.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: true)
        if offset > 0, !lines.isEmpty { lines.removeFirst() } // starts mid-line

        var prompt: String?
        var entry: TranscriptSnapshot.Entry?
        for line in lines.reversed() {
            if prompt != nil && entry != nil { break }
            let isUser = line.range(of: Markers.user) != nil
            let isAssistant = !isUser && line.range(of: Markers.assistant) != nil
            let isLastPrompt = !isUser && !isAssistant && line.range(of: Markers.lastPrompt) != nil
            guard isUser || isAssistant || isLastPrompt else { continue }
            guard let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { continue }

            switch object["type"] as? String {
            case "last-prompt":
                if prompt == nil, let text = object["lastPrompt"] as? String {
                    prompt = cleanPrompt(text)
                }
            case "user":
                guard object["isSidechain"] as? Bool != true else { continue }
                let parsed = parseUser(object)
                if entry == nil, let kind = parsed.kind { entry = .init(kind: kind, date: timestamp(object)) }
                if prompt == nil, let text = parsed.prompt { prompt = cleanPrompt(text) }
            case "assistant":
                guard entry == nil, object["isSidechain"] as? Bool != true,
                      let message = object["message"] as? [String: Any] else { continue }
                let blocks = message["content"] as? [[String: Any]] ?? []
                let usesTool = blocks.contains { $0["type"] as? String == "tool_use" }
                entry = .init(kind: usesTool ? .assistantToolUse : .assistantText, date: timestamp(object))
            default:
                continue
            }
        }
        return (prompt, entry)
    }

    private enum Markers {
        static let user = Data(#""type":"user""#.utf8)
        static let assistant = Data(#""type":"assistant""#.utf8)
        static let lastPrompt = Data(#""type":"last-prompt""#.utf8)
    }

    private static let interruptMarkers = [
        "[Request interrupted by user",
        "The user doesn't want to proceed with this tool use",
    ]

    /// Classifies a user line and extracts prompt text if it is a typed prompt.
    private static func parseUser(_ object: [String: Any]) -> (kind: TranscriptSnapshot.EntryKind?, prompt: String?) {
        guard let message = object["message"] as? [String: Any] else { return (nil, nil) }
        let isMeta = object["isMeta"] as? Bool == true

        if let text = message["content"] as? String {
            if interruptMarkers.contains(where: { text.contains($0) }) { return (.interrupt, nil) }
            if isMeta { return (nil, nil) }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            // Slash-command bookkeeping, local command output, system notices.
            if trimmed.hasPrefix("<") { return (.userPrompt, nil) }
            return (.userPrompt, trimmed)
        }

        guard let blocks = message["content"] as? [[String: Any]] else { return (nil, nil) }
        if blocks.contains(where: { $0["type"] as? String == "tool_result" }) {
            let interrupted = blocks.contains { block in
                let content = block["content"]
                let text = (content as? String)
                    ?? (content as? [[String: Any]])?.compactMap { $0["text"] as? String }.joined(separator: " ")
                    ?? ""
                return interruptMarkers.contains(where: { text.contains($0) })
            }
            return (interrupted ? .interrupt : .toolResult, nil)
        }
        let text = blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
            .joined(separator: " ")
        if interruptMarkers.contains(where: { text.contains($0) }) { return (.interrupt, nil) }
        if isMeta || text.isEmpty { return (nil, nil) }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return (.userPrompt, trimmed.hasPrefix("<") ? nil : trimmed)
    }

    private static func cleanPrompt(_ raw: String) -> String? {
        var text = raw.replacingOccurrences(of: "<[^>]{1,80}>", with: " ", options: .regularExpression)
        text = text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        guard !text.isEmpty else { return nil }
        let limit = 60
        if text.count > limit {
            return String(text.prefix(limit)).trimmingCharacters(in: .whitespaces) + "…"
        }
        return text
    }

    private static let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let isoFormatterNoFraction = ISO8601DateFormatter()

    private static func timestamp(_ object: [String: Any]) -> Date? {
        guard let raw = object["timestamp"] as? String else { return nil }
        return isoFormatter.date(from: raw) ?? isoFormatterNoFraction.date(from: raw)
    }
}
