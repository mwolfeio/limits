import Foundation

/// Each account's weekly usage over time, so the chart can show the past week. Recorded on every
/// refresh and kept a little longer than the chart shows. Codex also writes its limit readings into
/// its own session logs, so the account Codex is signed in to starts with its past week filled in.
/// Claude Code keeps no such record: Claude accounts fill in from the day Limits starts watching.
struct History {
    struct Sample: Codable {
        var t: Double                   // seconds since 1970
        var used: Double                // weekly limit, % used
        var resets: Double?             // when that window resets
    }

    private(set) var samples: [String: [Sample]] = [:]   // account id → oldest first

    static let file = AccountStore.support.appendingPathComponent("history.json")

    static func load() -> History {
        var h = History()
        if let data = try? Data(contentsOf: file), let s = try? JSONDecoder().decode([String: [Sample]].self, from: data) { h.samples = s }
        return h
    }

    func save() {
        guard let data = try? JSONEncoder().encode(samples) else { return }
        try? data.write(to: Self.file, options: [.atomic])
    }

    mutating func record(_ id: String, _ window: LimitWindow, at now: Date) {
        let sample = Sample(t: now.timeIntervalSince1970, used: window.usedPercent, resets: window.resetsAt?.timeIntervalSince1970)
        var list = samples[id, default: []]
        // A reading is good until the next one says otherwise, so an unchanged one adds nothing.
        if let last = list.last, last.used == sample.used, abs((last.resets ?? 0) - (sample.resets ?? 0)) < 120 { return }
        list.append(sample)
        let oldest = now.timeIntervalSince1970 - Limits.chartSpan - 86_400
        list.removeAll { $0.t < oldest }
        samples[id] = list
    }

    /// Weekly % used at a past moment: the latest reading before it (zero if that window has reset
    /// since), or nil if nothing that old is known.
    func used(_ id: String, at t: Double) -> Double? {
        guard let list = samples[id], let first = list.first, first.t <= t else { return nil }
        var lo = 0, hi = list.count - 1                  // last sample with t <= time
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if list[mid].t <= t { lo = mid } else { hi = mid - 1 }
        }
        let s = list[lo]
        if let resets = s.resets, t >= resets { return 0 }
        return s.used
    }

    /// Adds Codex's own readings of its weekly limit from the past week of session logs, for the
    /// times before Limits' first reading of that account.
    mutating func seedFromCodexLogs(accountId id: String, now: Date) {
        let firstOwn = samples[id]?.first?.t ?? now.timeIntervalSince1970
        let since = now.addingTimeInterval(-Limits.chartSpan - 86_400)
        var found: [Sample] = []
        let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/sessions")
        let cal = Calendar.current
        var day = cal.startOfDay(for: since)
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let marker = Data("\"used_percent\"".utf8)

        while day <= now {
            let c = cal.dateComponents([.year, .month, .day], from: day)
            let dir = root.appendingPathComponent(String(format: "%04d/%02d/%02d", c.year!, c.month!, c.day!))
            for name in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] where name.hasSuffix(".jsonl") {
                guard let data = try? Data(contentsOf: dir.appendingPathComponent(name), options: .mappedIfSafe) else { continue }
                for line in data.split(separator: UInt8(ascii: "\n")) where line.range(of: marker) != nil {
                    guard let o = JSONObject.parse(Data(line)), let ts = (o["timestamp"] as? String).flatMap(iso.date(from:)),
                          ts.timeIntervalSince1970 < firstOwn, ts >= since,
                          let limits = (o["payload"] as? [String: Any])?["rate_limits"] as? [String: Any] else { continue }
                    for key in ["primary", "secondary"] {
                        guard let w = limits[key] as? [String: Any], (w["window_minutes"] as? NSNumber)?.intValue == 10_080,
                              let used = (w["used_percent"] as? NSNumber)?.doubleValue else { continue }
                        found.append(Sample(t: ts.timeIntervalSince1970, used: used, resets: (w["resets_at"] as? NSNumber)?.doubleValue))
                    }
                }
            }
            day = cal.date(byAdding: .day, value: 1, to: day)!
        }
        guard !found.isEmpty else { return }
        samples[id] = (found + (samples[id] ?? [])).sorted { $0.t < $1.t }
    }
}

/// What the chart draws: for each service, the share of all its accounts' weekly allowance that is
/// free, from a week ago to a week ahead. The future assumes no more use, so it only moves when a
/// limit resets: that is when "available" jumps back up.
struct ChartData {
    struct Series {
        let provider: Provider
        let values: [Double?]           // one per step; nil where the past isn't known
    }

    static let step: TimeInterval = 15 * 60
    let start: Date
    let now: Date
    let series: [Series]

    var end: Date { start.addingTimeInterval(Limits.chartSpan * 2) }
    var count: Int { Int(Limits.chartSpan * 2 / Self.step) + 1 }
    func time(at i: Int) -> Date { start.addingTimeInterval(Double(i) * Self.step) }
    var nowIndex: Int { Int((now.timeIntervalSince(start) / Self.step).rounded()) }

    /// `accounts`: each account's id and its current weekly limit (nil if unknown right now).
    static func make(accounts: [(provider: Provider, id: String, weekly: LimitWindow?)], history: History, now: Date) -> ChartData {
        let start = now.addingTimeInterval(-Limits.chartSpan)
        let count = Int(Limits.chartSpan * 2 / step) + 1
        var series: [Series] = []
        for provider in Provider.allCases {
            let mine = accounts.filter { $0.provider == provider && $0.weekly != nil }
            guard !mine.isEmpty else { continue }
            let values: [Double?] = (0..<count).map { i in
                let t = start.addingTimeInterval(Double(i) * step)
                var free = 0.0
                for a in mine {
                    let used: Double
                    if t >= now {
                        // No more use from here on: unchanged until the reset, then all of it back.
                        used = a.weekly!.resetsAt.map { t >= $0 } == true ? 0 : a.weekly!.usedPercent
                    } else if let past = history.used(a.id, at: t.timeIntervalSince1970) {
                        used = past
                    } else {
                        return nil
                    }
                    free += 100 - min(100, used)
                }
                return free / Double(mine.count)
            }
            series.append(Series(provider: provider, values: values))
        }
        return ChartData(start: start, now: now, series: series)
    }
}
