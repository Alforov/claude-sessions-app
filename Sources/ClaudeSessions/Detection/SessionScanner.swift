import Darwin
import Foundation

/// Combines processes, hook state files, Claude Code's registry and transcripts
/// into the list shown in the menu. Not thread-safe: call from one queue.
final class SessionScanner {
    private let processes = ProcessScanner()
    private let registry = SessionRegistry()
    private let hooks = HookStatusStore()
    private let transcripts = TranscriptReader()

    func scan(now: Date = Date()) -> [Session] {
        let procs = processes.scan()
        let statuses = hooks.load(now: now)

        // Newest state file per PID and per session id.
        var hookByPID: [pid_t: HookStatus] = [:]
        var hookBySession: [String: HookStatus] = [:]
        for status in statuses {
            if hookByPID[status.pid].map({ $0.updatedAt < status.updatedAt }) ?? true {
                hookByPID[status.pid] = status
            }
            hookBySession[status.sessionID] = status
        }

        struct Partial {
            let process: ClaudeProcess
            let cwd: String
            let registry: SessionRegistry.Entry?
            let hook: HookStatus?
        }

        let partials: [Partial] = procs.map { process in
            let entry = registry.entry(for: process.pid, processStart: process.startTime)
            var hook = hookByPID[process.pid]
            if hook == nil, let id = entry?.sessionID { hook = hookBySession[id] }
            // A state file can't predate the process that wrote it.
            if let h = hook, h.updatedAt < process.startTime.addingTimeInterval(-2) { hook = nil }
            let cwd = process.cwd ?? entry?.cwd ?? "/"
            return Partial(process: process, cwd: cwd, registry: entry, hook: hook)
        }

        // Guessing "newest transcript in the folder" is only safe when one
        // session runs in that folder.
        var sessionsPerFolder: [String: Int] = [:]
        for p in partials { sessionsPerFolder[p.cwd, default: 0] += 1 }

        var transcriptPaths = Set<String>()
        let sessions: [Session] = partials.map { p in
            var sessionID = p.hook?.sessionID ?? p.registry?.sessionID
            var snapshot: TranscriptSnapshot?
            let alone = sessionsPerFolder[p.cwd] == 1
            if let found = transcripts.transcriptPath(cwd: p.cwd, sessionID: sessionID),
               found.exact || alone {
                transcriptPaths.insert(found.path)
                snapshot = transcripts.snapshot(atPath: found.path)
                // A transcript that predates this process belongs to an older session.
                if !found.exact, let s = snapshot, s.modified < p.process.startTime {
                    snapshot = nil
                } else if sessionID == nil {
                    sessionID = ((found.path as NSString).lastPathComponent as NSString).deletingPathExtension
                }
            }

            let lastActivity = [snapshot?.modified, p.hook?.updatedAt, p.registry?.statusUpdatedAt]
                .compactMap { $0 }
                .max()
            let (state, source) = Self.resolveState(hook: p.hook, registry: p.registry, transcript: snapshot, now: now)
            let isDesktop = p.registry?.entrypoint?.lowercased().contains("desktop") == true

            return Session(
                pid: p.process.pid,
                startTime: p.process.startTime,
                cwd: p.cwd,
                origin: isDesktop ? .desktop : p.process.origin,
                sessionID: sessionID,
                state: state,
                stateSource: source,
                lastActivity: lastActivity,
                lastPrompt: snapshot?.lastPrompt,
                host: p.process.host
            )
        }

        registry.prune(keeping: Set(procs.map(\.pid)))
        transcripts.prune(keeping: transcriptPaths)

        return sessions.sorted { a, b in
            if a.state.sortRank != b.state.sortRank { return a.state.sortRank < b.state.sortRank }
            let la = a.lastActivity ?? a.startTime
            let lb = b.lastActivity ?? b.startTime
            if la != lb { return la > lb }
            return a.pid < b.pid
        }
    }

    /// Hook state is exact. A few corrections cover events Claude Code has no
    /// hook for; without hooks the state is estimated.
    static func resolveState(
        hook: HookStatus?,
        registry: SessionRegistry.Entry?,
        transcript: TranscriptSnapshot?,
        now: Date
    ) -> (SessionState, StateSource) {
        let last = transcript?.lastEntry

        if let hook {
            switch hook.state {
            case .working:
                // Esc interrupts a turn without firing Stop.
                if let last, last.kind == .interrupt, let date = last.date,
                   date >= hook.updatedAt.addingTimeInterval(-1) {
                    return (.yourTurn, .hook)
                }
                if registry?.status == "idle", let changed = registry?.statusUpdatedAt,
                   changed > hook.updatedAt.addingTimeInterval(2) {
                    return (.yourTurn, .hook)
                }
                return (.working, .hook)
            case .needsAttention:
                // The prompt was answered: the conversation moved on afterwards.
                if let last, let date = last.date, date > hook.updatedAt.addingTimeInterval(1) {
                    return (last.kind == .interrupt ? .yourTurn : .working, .hook)
                }
                return (.needsAttention, .hook)
            case .yourTurn, .idle:
                return (hook.state, .hook)
            }
        }

        let turnEnded = last?.kind == .assistantText || last?.kind == .interrupt
        if let status = registry?.status {
            switch status {
            case "busy": return (.working, .registry)
            case "idle": return (turnEnded ? .yourTurn : .idle, .registry)
            default: break
            }
        }

        if let transcript {
            if now.timeIntervalSince(transcript.modified) < 10, !turnEnded { return (.working, .inferred) }
            if turnEnded { return (.yourTurn, .inferred) }
        }
        return (.idle, .inferred)
    }
}
