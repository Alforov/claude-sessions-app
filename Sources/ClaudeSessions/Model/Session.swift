import Foundation

/// What a session is doing, as far as we can tell.
enum SessionState: String, Equatable {
    case working
    case yourTurn = "your_turn"
    case needsAttention = "needs_attention"
    case idle

    var label: String {
        switch self {
        case .working: return "working"
        case .yourTurn: return "your turn"
        case .needsAttention: return "needs attention"
        case .idle: return "idle"
        }
    }

    /// Sort order in the menu: what needs the user comes first.
    var sortRank: Int {
        switch self {
        case .needsAttention: return 0
        case .yourTurn: return 1
        case .working: return 2
        case .idle: return 3
        }
    }
}

/// Where the state came from: exact (hook) or estimated.
enum StateSource: Equatable {
    case hook
    case registry
    case inferred

    var isExact: Bool { self == .hook }
}

/// The app (or environment) that started the session.
enum Origin: String, Equatable {
    case terminal = "Terminal"
    case iTerm = "iTerm2"
    case ghostty = "Ghostty"
    case warp = "Warp"
    case zed = "Zed"
    case vsCode = "VS Code"
    case cursor = "Cursor"
    case windsurf = "Windsurf"
    case jetBrains = "JetBrains"
    case kitty = "kitty"
    case wezTerm = "WezTerm"
    case alacritty = "Alacritty"
    case tmux = "tmux"
    case ssh = "SSH"
    case desktop = "Desktop"
    case other = "Other"

    var label: String { rawValue }
}

struct Session: Identifiable, Equatable {
    let pid: pid_t
    let startTime: Date
    let cwd: String
    let origin: Origin
    let sessionID: String?
    let state: SessionState
    let stateSource: StateSource
    let lastActivity: Date?
    let lastPrompt: String?
    /// Where the session lives, for "Show in …".
    let host: SessionHost

    /// Stable across refreshes, unique even if a PID is reused.
    var id: String { "\(pid)-\(Int(startTime.timeIntervalSince1970))" }

    var projectName: String {
        let name = (cwd as NSString).lastPathComponent
        return name.isEmpty ? cwd : name
    }

    var shortPath: String { Paths.abbreviate(cwd) }
}

/// The app (and terminal) a session runs in.
struct SessionHost: Equatable {
    /// The session's controlling terminal, e.g. "/dev/ttys003".
    var tty: String?
    /// The .app bundle found by walking up the parent processes.
    var appPath: String?
    /// The tmux binary, when the session runs inside tmux.
    var tmuxPath: String?

    static let none = SessionHost()
}
