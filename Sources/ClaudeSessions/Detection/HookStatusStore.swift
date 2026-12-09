import Darwin
import Foundation

/// A state file written by the hook script.
struct HookStatus {
    let sessionID: String
    let state: SessionState
    let event: String
    let pid: pid_t
    let updatedAt: Date
}

/// Reads `~/.claude/session-status/*.json` and removes files whose session is gone.
final class HookStatusStore {
    private var cache: [String: (mtime: timespec, status: HookStatus?)] = [:]

    func load(now: Date = Date()) -> [HookStatus] {
        let dir = Paths.statusDir
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else {
            cache.removeAll()
            return []
        }

        var result: [HookStatus] = []
        var seen = Set<String>()
        for name in names {
            let path = dir.appendingPathComponent(name).path
            var st = stat()
            guard stat(path, &st) == 0 else { continue }
            let modified = Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec))

            // A temp file from a hook that was killed mid-write.
            if name.hasPrefix(".") {
                if name.hasSuffix(".tmp"), now.timeIntervalSince(modified) > 60 { unlink(path) }
                continue
            }
            guard name.hasSuffix(".json") else { continue }
            seen.insert(name)

            let status: HookStatus?
            if let cached = cache[name],
               cached.mtime.tv_sec == st.st_mtimespec.tv_sec,
               cached.mtime.tv_nsec == st.st_mtimespec.tv_nsec {
                status = cached.status
            } else {
                status = Self.parse(path: path)
                cache[name] = (st.st_mtimespec, status)
            }

            guard let status else {
                // Not ours or unreadable; clear it once it has had time to settle.
                if now.timeIntervalSince(modified) > 300 { unlink(path) }
                continue
            }
            if Self.isStale(status) {
                unlink(path)
                continue
            }
            result.append(status)
        }
        cache = cache.filter { seen.contains($0.key) }
        return result
    }

    /// The owning Claude Code process has exited, or its PID now belongs to a
    /// process that started after the file was written.
    private static func isStale(_ status: HookStatus) -> Bool {
        guard status.pid > 1, LibProc.isAlive(status.pid) else { return true }
        if let info = LibProc.bsdInfo(status.pid),
           info.startTime > status.updatedAt.addingTimeInterval(2) {
            return true
        }
        return false
    }

    private static func parse(path: String) -> HookStatus? {
        guard let data = FileManager.default.contents(atPath: path),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sessionID = object["session_id"] as? String,
              let rawState = object["state"] as? String,
              let state = SessionState(rawValue: rawState)
        else { return nil }
        let pid = (object["pid"] as? Int).map { pid_t(truncatingIfNeeded: $0) } ?? 0
        let updated = (object["updated_at"] as? Double).map { Date(timeIntervalSince1970: $0) } ?? .distantPast
        return HookStatus(
            sessionID: sessionID,
            state: state,
            event: object["event"] as? String ?? "",
            pid: pid,
            updatedAt: updated
        )
    }
}
