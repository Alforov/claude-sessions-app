import Foundation

enum Format {
    /// 42s, 12m, 3h 5m, 2d 4h
    static func duration(_ interval: TimeInterval) -> String {
        let seconds = max(0, Int(interval))
        if seconds < 60 { return "\(seconds)s" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes)m" }
        let hours = minutes / 60
        if hours < 24 { return minutes % 60 == 0 ? "\(hours)h" : "\(hours)h \(minutes % 60)m" }
        let days = hours / 24
        return hours % 24 == 0 ? "\(days)d" : "\(days)d \(hours % 24)h"
    }

    /// The largest unit only: 8s, 12m, 3h, 2d
    static func shortDuration(_ interval: TimeInterval) -> String {
        let seconds = max(0, Int(interval))
        if seconds < 60 { return "\(seconds)s" }
        if seconds < 3600 { return "\(seconds / 60)m" }
        if seconds < 86400 { return "\(seconds / 3600)h" }
        return "\(seconds / 86400)d"
    }

    static func uptime(since start: Date, now: Date) -> String {
        "up " + duration(now.timeIntervalSince(start))
    }

    /// "active 8s ago" for the last two minutes, then "idle 12m".
    /// "active 8s ago" / "idle 12m". A session that is working (for example
    /// during a long tool call) is never called idle: "last output 4m ago".
    static func activity(_ last: Date?, now: Date, working: Bool = false) -> String? {
        guard let last else { return nil }
        let elapsed = now.timeIntervalSince(last)
        if elapsed < 120 { return "active \(shortDuration(elapsed)) ago" }
        if working { return "last output \(shortDuration(elapsed)) ago" }
        return "idle \(shortDuration(elapsed))"
    }
}
