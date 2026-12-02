import Foundation

enum Provider: String, Codable, CaseIterable {
    case claude, codex, cursor

    var title: String {
        switch self { case .claude: return "Claude Code"; case .codex: return "Codex"; case .cursor: return "Cursor / Grok" }
    }
    var chartTitle: String { self == .cursor ? "Cursor" : title }
    var addTitle: String {
        switch self {
        case .claude: return "Add a Claude Account…"
        case .codex: return "Add a Codex or OpenAI Account…"
        case .cursor: return "Connect Cursor / Grok…"
        }
    }
    var symbol: String {
        switch self { case .claude: return "sparkle"; case .codex: return "chevron.left.forwardslash.chevron.right"; case .cursor: return "cursorarrow" }
    }
    var usagePage: URL {
        switch self {
        case .claude: return URL(string: "https://claude.ai/settings/usage")!
        case .codex: return URL(string: "https://chatgpt.com/codex/settings/usage")!
        case .cursor: return URL(string: "https://cursor.com/dashboard?tab=usage")!
        }
    }
}

/// One usage limit, e.g. Claude's weekly limit or Codex's 5-hour limit.
struct LimitWindow: Equatable {
    let name: String
    let usedPercent: Double          // 0…100
    let resetsAt: Date?
    let length: TimeInterval

    var leftPercent: Double { min(100, max(0, 100 - usedPercent)) }

    static func name(forLength seconds: TimeInterval) -> String {
        switch seconds {
        case 7 * 86_400: return "Weekly"
        case let s where s >= 86_400: return "\(Int((s / 86_400).rounded()))-Day"
        default: return "\(Int((seconds / 3600).rounded()))-Hour"
        }
    }
}

/// Limit resets granted to an account and not used yet. `model` nil: resets the whole weekly limit;
/// otherwise only that model's own limit (e.g. "Fable").
struct ResetCount: Equatable {
    var model: String?
    var available: Int
}

/// What one account looks like right now.
struct UsageSnapshot {
    var email: String?
    var plan: String?
    var windows: [LimitWindow]
    var resets: [ResetCount] = []
    var note: String?
    var credits: String?             // Codex: "18,171 credits"

    /// The all-models weekly limit (or the longest one there is): the chart, totals and the icon use it.
    var weekly: LimitWindow? { windows.first { $0.name == "Weekly" } ?? windows.first { $0.name == "Total" } ?? windows.max { $0.length < $1.length } }
}

enum UsageError: Error, CustomStringConvertible {
    case signedOut(String)           // no usable sign-in; the text says what to do
    case http(Int)
    case rateLimited
    case badResponse

    var description: String {
        switch self {
        case .signedOut(let hint): return hint
        case .http(let code): return "Couldn't check (error \(code))"
        case .rateLimited: return "Checked too often, trying again soon"
        case .badResponse: return "Couldn't read the answer"
        }
    }
}

/// Thresholds and timings. Change them here.
enum Limits {
    /// Bars and the menu bar icon turn yellow at this much used, red at `redUsed`.
    static let yellowUsed: Double = 75
    static let redUsed: Double = 90
    /// Background refresh, and the age at which opening the menu refreshes first.
    static let refreshInterval: TimeInterval = 5 * 60
    static let staleOnOpen: TimeInterval = 2 * 60
    /// After a "too many requests" answer, wait this long before asking that account again.
    static let rateLimitBackoff: TimeInterval = 10 * 60
    /// The chart shows this far back and this far ahead, and history is kept this long.
    static let chartSpan: TimeInterval = 7 * 86_400
}

// MARK: Formatting

enum Format {
    static func percent(_ value: Double) -> String { "\(Int(value.rounded()))%" }

    /// Time until a reset: "5d 11h", "3h 20m", "9m", "now".
    static func countdown(_ date: Date?, now: Date = Date()) -> String {
        guard let date else { return "" }
        let minutes = Int((date.timeIntervalSince(now) / 60).rounded())
        guard minutes > 0 else { return "now" }
        let (d, h, m) = (minutes / 1440, minutes % 1440 / 60, minutes % 60)
        return d > 0 ? (h > 0 ? "\(d)d \(h)h" : "\(d)d") : h > 0 ? (m > 0 ? "\(h)h \(m)m" : "\(h)h") : "\(m)m"
    }

    static func when(_ date: Date, now: Date = Date()) -> String {
        // Resets come back as e.g. 7:59:59.9; show the minute they mean.
        let date = Date(timeIntervalSince1970: (date.timeIntervalSince1970 / 60).rounded() * 60)
        let cal = Calendar.current
        let f = DateFormatter()
        let minutes = cal.component(.minute, from: date) == 0 ? "" : ":mm"
        if cal.isDate(date, inSameDayAs: now) {
            f.dateFormat = "h\(minutes) a"
        } else if date.timeIntervalSince(now) < 6 * 86_400 {
            f.dateFormat = "EEE h\(minutes) a"
        } else {
            f.dateFormat = "MMM d"
        }
        return f.string(from: date)
    }

    /// Plan names as the companies write them: "max" + "default_claude_max_20x" → "Max 20x".
    static func plan(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        let words = raw.replacingOccurrences(of: "_", with: " ").split(separator: " ")
        return words.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }
}
