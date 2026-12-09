import Foundation

/// What the menu-bar icon shows. Kept separate from `SessionStore` so the
/// status item only re-renders when the count or the attention flag changes.
final class MenuBarModel: ObservableObject {
    @Published private(set) var count = 0
    @Published private(set) var needsAttention = false

    func update(count: Int, needsAttention: Bool) {
        if self.count != count { self.count = count }
        if self.needsAttention != needsAttention { self.needsAttention = needsAttention }
    }
}

/// Scans on a background queue every 3 seconds, and right away when the hook
/// state folder (or Claude Code's registry folder) changes.
///
/// To keep idle CPU near zero, the menu's list is republished on every scan
/// only while the menu is open. While it is closed, it is republished when
/// something visible changes (a session appears or ends, a status changes)
/// and at least every 30 seconds.
final class SessionStore: ObservableObject {
    static let shared = SessionStore()

    @Published private(set) var sessions: [Session] = []
    @Published private(set) var now = Date()
    @Published private(set) var hookState: HookInstallState = .notInstalled
    @Published private(set) var hasLoaded = false

    let menuBar = MenuBarModel()

    /// Called on the main queue when a session starts needing the user.
    var onNeedsAttention: ((Session) -> Void)?

    private let scanner = SessionScanner()
    private let queue = DispatchQueue(label: "ClaudeSessions.scan", qos: .utility)
    private var timer: DispatchSourceTimer?
    // Confined to `queue`.
    private var watchers: [String: DirectoryWatcher] = [:]
    private var refreshPending = false
    // Confined to main.
    private var previousStates: [String: SessionState] = [:]
    private var latest: [Session] = []
    private var lastPublished = Date.distantPast
    private var menuVisible = false

    func start() {
        guard timer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .seconds(3), leeway: .milliseconds(500))
        timer.setEventHandler { [weak self] in self?.performScan() }
        timer.resume()
        self.timer = timer
    }

    /// Re-scans shortly, coalescing bursts of file events into one scan.
    func refreshSoon() {
        queue.async { [weak self] in
            guard let self, !self.refreshPending else { return }
            self.refreshPending = true
            self.queue.asyncAfter(deadline: .now() + .milliseconds(120)) {
                self.refreshPending = false
                self.performScan()
            }
        }
    }

    /// Called (on main) when the menu window opens or closes.
    func setMenuVisible(_ visible: Bool) {
        guard visible != menuVisible else { return }
        menuVisible = visible
        if visible {
            publish(latest)
            refreshSoon()
        }
    }

    /// Fills the store without starting the timer (used by `--render`).
    func loadOnce() {
        apply(sessions: scanner.scan(), hookState: HookInstaller.currentState())
    }

    /// Shows fixed sessions instead of scanning (used by `--render --demo`).
    func loadPreview(_ sessions: [Session], hookState: HookInstallState) {
        apply(sessions: sessions, hookState: hookState)
    }

    private func performScan() {
        updateWatchers()
        let sessions = scanner.scan()
        let hookState = HookInstaller.currentState()
        DispatchQueue.main.async { [weak self] in
            self?.apply(sessions: sessions, hookState: hookState)
        }
    }

    /// Watches folders that exist, and picks them up once they're created.
    private func updateWatchers() {
        for dir in [Paths.statusDir.path, Paths.registryDir.path] {
            if let watcher = watchers[dir], watcher.isValid { continue }
            watchers[dir] = DirectoryWatcher(path: dir, queue: queue) { [weak self] in
                self?.refreshSoon()
            }
        }
    }

    private func apply(sessions: [Session], hookState: HookInstallState) {
        if hasLoaded {
            for session in sessions
            where session.state == .needsAttention && previousStates[session.id] != .needsAttention {
                onNeedsAttention?(session)
            }
        }
        previousStates = Dictionary(sessions.map { ($0.id, $0.state) }, uniquingKeysWith: { first, _ in first })
        latest = sessions
        menuBar.update(count: sessions.count, needsAttention: sessions.contains { $0.state == .needsAttention })

        if self.hookState != hookState { self.hookState = hookState }
        let due = menuVisible
            || !hasLoaded
            || !Self.sameListing(self.sessions, sessions)
            || Date().timeIntervalSince(lastPublished) >= 30
        if due { publish(sessions) }
        if !hasLoaded { hasLoaded = true }
    }

    private func publish(_ sessions: [Session]) {
        now = Date()
        lastPublished = now
        if self.sessions != sessions { self.sessions = sessions }
    }

    /// Equal apart from activity timestamps, which only matter while the menu is open.
    private static func sameListing(_ a: [Session], _ b: [Session]) -> Bool {
        guard a.count == b.count else { return false }
        return zip(a, b).allSatisfy { x, y in
            x.id == y.id && x.state == y.state && x.stateSource == y.stateSource
                && x.sessionID == y.sessionID && x.lastPrompt == y.lastPrompt
                && x.cwd == y.cwd && x.origin == y.origin
        }
    }
}
