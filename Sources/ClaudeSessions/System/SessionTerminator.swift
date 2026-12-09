import Darwin
import Foundation

/// Stops a Claude Code session and every process it started (shell commands,
/// MCP servers, dev servers run in the background…).
enum SessionTerminator {
    /// A process, identified by PID *and* start time so a reused PID is never signalled.
    struct Proc: Equatable {
        let pid: pid_t
        let ppid: pid_t
        let startTime: Date
        let name: String
    }

    struct Plan {
        let session: Session
        let root: Proc
        /// Everything started by the session, parents before children.
        let descendants: [Proc]
    }

    struct Outcome {
        let stopped: Int
        /// Processes still running afterwards (e.g. owned by root via sudo).
        let survivors: [Proc]
    }

    /// Snapshot of the session's process tree, or nil when it has already ended.
    static func plan(for session: Session) -> Plan? {
        guard let info = LibProc.bsdInfo(session.pid),
              abs(info.startTime.timeIntervalSince(session.startTime)) < 1
        else { return nil }
        let root = Proc(pid: info.pid, ppid: info.ppid, startTime: info.startTime, name: displayName(info))

        var children: [pid_t: [LibProc.BSDInfo]] = [:]
        for pid in LibProc.pids(ownedBy: getuid()) where pid != root.pid {
            guard let child = LibProc.bsdInfo(pid) else { continue }
            children[child.ppid, default: []].append(child)
        }
        var descendants: [Proc] = []
        var queue = [(pid: root.pid, start: root.startTime)]
        while !queue.isEmpty {
            let parent = queue.removeFirst()
            // A child can't be older than its parent; anything else is a stale PID.
            for kid in children[parent.pid] ?? [] where kid.startTime >= parent.start.addingTimeInterval(-1) {
                descendants.append(Proc(pid: kid.pid, ppid: kid.ppid, startTime: kid.startTime, name: displayName(kid)))
                queue.append((kid.pid, kid.startTime))
            }
        }
        return Plan(session: session, root: root, descendants: descendants)
    }

    /// Blocking (up to ~6 s): call off the main thread.
    static func execute(_ plan: Plan) -> Outcome {
        let everything = [plan.root] + plan.descendants

        // 1. Ask Claude Code to exit, so it saves the conversation, runs its
        //    SessionEnd hooks and shuts down its MCP servers itself.
        signal(plan.root, SIGTERM)
        wait(for: [plan.root], upTo: 3)

        // 2. Then whatever it started that is still running.
        let remaining = plan.descendants.filter(isRunning)
        remaining.forEach { signal($0, SIGTERM) }
        wait(for: remaining, upTo: 2)

        // 3. Force anything that ignored SIGTERM.
        let stubborn = everything.filter(isRunning)
        stubborn.forEach { signal($0, SIGKILL) }
        wait(for: stubborn, upTo: 1)

        let survivors = everything.filter(isRunning)
        return Outcome(stopped: everything.count - survivors.count, survivors: survivors)
    }

    // MARK: -

    private static func isRunning(_ proc: Proc) -> Bool {
        guard let info = LibProc.bsdInfo(proc.pid) else { return false }
        // Zombies keep their PID until reaped by the parent; they're done.
        guard abs(info.startTime.timeIntervalSince(proc.startTime)) < 1 else { return false }
        return !isZombie(proc.pid)
    }

    private static func isZombie(_ pid: pid_t) -> Bool {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return false }
        return info.pbi_status == UInt32(SZOMB)
    }

    private static func signal(_ proc: Proc, _ sig: Int32) {
        guard isRunning(proc) else { return }
        kill(proc.pid, sig)
    }

    private static func wait(for procs: [Proc], upTo seconds: TimeInterval) {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline, procs.contains(where: isRunning) {
            usleep(100_000)
        }
    }

    private static func displayName(_ info: LibProc.BSDInfo) -> String {
        // argv[0] is more telling than p_comm for node/python scripts and Claude's tools.
        let args = LibProc.arguments(info.pid)
        if let first = args.first {
            let base = (first as NSString).lastPathComponent
            if ["node", "bun", "python", "python3", "deno", "npx", "uvx", "uv"].contains(base), args.count > 1 {
                let script = (args[1] as NSString).lastPathComponent
                return "\(base) \(script)"
            }
            if !base.isEmpty { return base }
        }
        return info.comm
    }
}
