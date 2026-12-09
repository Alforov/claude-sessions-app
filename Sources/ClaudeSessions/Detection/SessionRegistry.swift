import Darwin
import Foundation

/// Reads Claude Code's own per-process registry, `~/.claude/sessions/<pid>.json`,
/// which recent versions keep up to date. It is optional: older versions don't
/// write it, and every field is treated as a hint. Only `<pid>.json` is read;
/// nothing else in that folder is touched.
final class SessionRegistry {
    struct Entry {
        let sessionID: String?
        let cwd: String?
        let status: String?
        let statusUpdatedAt: Date?
        let startedAt: Date?
        let entrypoint: String?
    }

    private var cache: [pid_t: (mtime: timespec, entry: Entry?)] = [:]

    func entry(for pid: pid_t, processStart: Date) -> Entry? {
        let path = Paths.registryDir.appendingPathComponent("\(pid).json").path
        var st = stat()
        guard stat(path, &st) == 0 else {
            cache[pid] = nil
            return nil
        }

        let entry: Entry?
        if let cached = cache[pid],
           cached.mtime.tv_sec == st.st_mtimespec.tv_sec,
           cached.mtime.tv_nsec == st.st_mtimespec.tv_nsec {
            entry = cached.entry
        } else {
            entry = Self.parse(path: path, pid: pid)
            cache[pid] = (st.st_mtimespec, entry)
        }

        // A file left behind by an earlier process that had the same PID.
        if let started = entry?.startedAt, started < processStart.addingTimeInterval(-120) { return nil }
        return entry
    }

    func prune(keeping pids: Set<pid_t>) {
        cache = cache.filter { pids.contains($0.key) }
    }

    private static func parse(path: String, pid: pid_t) -> Entry? {
        guard let data = FileManager.default.contents(atPath: path),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        if let filePID = object["pid"] as? Int, filePID != Int(pid) { return nil }

        func date(_ key: String) -> Date? {
            guard let ms = object[key] as? Double else { return nil }
            return Date(timeIntervalSince1970: ms / 1000)
        }
        return Entry(
            sessionID: object["sessionId"] as? String,
            cwd: object["cwd"] as? String,
            status: object["status"] as? String,
            statusUpdatedAt: date("statusUpdatedAt"),
            startedAt: date("startedAt"),
            entrypoint: object["entrypoint"] as? String
        )
    }
}
