import AppKit

/// `--dump`: every account and its limits, fetched now. Never renews a sign-in (only the running
/// app does that), so it is safe to run while Limits is open.
enum Dump {
    static func run() -> Never {
        let refs = AccountStore.refs(saved: AccountStore.load())
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            if refs.isEmpty { print("No accounts: Claude Code, Codex and Cursor aren't signed in, and none were added.") }
            for ref in refs {
                let (result, _) = await UsageFetcher.fetch(ref, canRenew: false)
                let tag = [ref.isCurrent ? "in use on this Mac" : nil, ref.saved != nil ? "added in Limits" : nil].compactMap { $0 }
                switch result {
                case .success(let s):
                    print("\(ref.provider.title)  \(s.email ?? ref.email ?? ref.accountId)  \(s.plan ?? "")  (\(tag.joined(separator: ", ")))")
                    for w in s.windows {
                        print("  \(w.name.padding(toLength: 8, withPad: " ", startingAt: 0)) \(Format.percent(w.usedPercent).padding(toLength: 5, withPad: " ", startingAt: 0)) used, resets in \(Format.countdown(w.resetsAt))")
                    }
                    let resets = s.resets.map { "\($0.available) \($0.model.map { "\($0) " } ?? "")reset\($0.available == 1 ? "" : "s")" }
                    if !resets.isEmpty || s.credits != nil {
                        print("  " + (resets.map { $0 + " left" } + [s.credits].compactMap { $0 }).joined(separator: " · "))
                    }
                case .failure(let e):
                    print("\(ref.provider.title)  \(ref.email ?? ref.accountId)  (\(tag.joined(separator: ", ")))\n  \(e)")
                }
            }
            done.signal()
        }
        done.wait()
        exit(0)
    }
}

/// `--snapshot DIR`: renders the menu with made-up accounts, and the menu bar icon, to PNGs.
@MainActor
enum Snapshot {
    static func run(dir: String) {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let now = Date()
        func w(_ name: String, _ used: Double, resetsIn: TimeInterval, length: TimeInterval) -> LimitWindow {
            LimitWindow(name: name, usedPercent: used, resetsAt: now.addingTimeInterval(resetsIn), length: length)
        }
        let week: TimeInterval = 7 * 86_400
        let day: TimeInterval = 86_400
        let accounts: [AccountRowView.Model] = [
            .init(provider: .claude, name: "matt@example.com", isCurrent: true,
                  windows: [w("Weekly", 89, resetsIn: 5.4 * day, length: week), w("Fable", 100, resetsIn: 5.4 * day, length: week)],
                  resets: [.init(model: nil, available: 1), .init(model: "Fable", available: 1)]),
            .init(provider: .claude, name: "work@example.com", isCurrent: false,
                  windows: [w("Weekly", 100, resetsIn: 3.5 * day, length: week), w("Fable", 61, resetsIn: 3.5 * day, length: week)],
                  resets: [.init(model: nil, available: 1), .init(model: "Fable", available: 1)]),
            .init(provider: .claude, name: "side@example.com", isCurrent: false,
                  windows: [w("Weekly", 7, resetsIn: 6.2 * day, length: week), w("Fable", 9, resetsIn: 6.2 * day, length: week)],
                  resets: [.init(model: nil, available: 4), .init(model: "Fable", available: 0)]),
            .init(provider: .codex, name: "matt@example.com", isCurrent: true,
                  windows: [w("Weekly", 1, resetsIn: 6.9 * day, length: week)], resets: [.init(model: nil, available: 0)],
                  credits: "18,171 credits"),
            .init(provider: .cursor, name: "cursor@example.com", isCurrent: true,
                  windows: [w("Total", 21, resetsIn: 28 * day, length: 30 * day),
                            w("Auto", 19, resetsIn: 28 * day, length: 30 * day),
                            w("API", 100, resetsIn: 28 * day, length: 30 * day),
                            LimitWindow(name: "Grok Bot", usedPercent: 0, resetsAt: nil, length: week)]),
        ]

        // A made-up past week that ends at the numbers above: steady use through each window.
        var history = History()
        for (i, a) in accounts.enumerated() {
            guard let weekly = a.windows.first, let resets = weekly.resetsAt else { continue }
            let windowStart = resets.addingTimeInterval(-week)
            var t = now.addingTimeInterval(-week - day)
            while t <= now {
                let inWindow = t >= windowStart
                let from = inWindow ? windowStart : windowStart.addingTimeInterval(-week)
                let target = inWindow ? weekly.usedPercent : (a.provider == .codex ? 80 : 95)
                let end = inWindow ? now : windowStart
                let used = min(target, target * t.timeIntervalSince(from) / end.timeIntervalSince(from))
                history.record("snap\(i)", LimitWindow(name: "Weekly", usedPercent: used.rounded(),
                               resetsAt: inWindow ? resets : windowStart, length: week), at: t)
                t = t.addingTimeInterval(3 * 3600)
            }
        }
        let chart = ChartData.make(accounts: accounts.enumerated().map { ($1.provider, "snap\($0)", $1.windows.first) }, history: history, now: now)
        menu(accounts, chart: chart, dark: true, hover: 1, to: "\(dir)/menu-dark.png")
        menu(accounts, chart: chart, dark: false, hover: nil, to: "\(dir)/menu-light.png")
        glyphSheet(to: "\(dir)/glyphs.png")
        print("Wrote snapshots to \(dir)")
    }

    private static func menu(_ accounts: [AccountRowView.Model], chart data: ChartData, dark: Bool, hover: Int?, to path: String) {
        let chart = ChartView()
        chart.data = data
        var views: [MenuRowView] = [chart]
        for provider in Provider.allCases {
            views.append(SeparatorView())
            views.append(SmallTextView(provider.title))
            for (i, model) in accounts.enumerated() where model.provider == provider {
                let row = AccountRowView(model)
                row.forceHighlight = i == hover
                views.append(row)
            }
        }
        views += [SeparatorView(), PlainRowView("Add Account")]   // the real one is a standard item with a submenu

        let height = 10 + views.reduce(0) { $0 + $1.frame.height }
        let container = FlippedView(frame: NSRect(x: 0, y: 0, width: MenuStyle.width, height: height))
        container.background = dark ? NSColor(srgbRed: 31 / 255, green: 31 / 255, blue: 31 / 255, alpha: 1) : NSColor(srgbRed: 236 / 255, green: 236 / 255, blue: 236 / 255, alpha: 1)
        container.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        var y: CGFloat = 5
        for v in views {
            v.frame.origin.y = y
            y += v.frame.height
            container.addSubview(v)
        }
        save(render(container, scale: 2), to: path)
    }

    private static func glyphSheet(to path: String) {
        let cell = NSSize(width: 34, height: 24)
        let states: [[Double?]] = [[20, 45], [80, 40], [30, 94], [nil, nil], [55]]
        let sheet = FlippedView(frame: NSRect(x: 0, y: 0, width: cell.width * 2, height: cell.height * CGFloat(states.count)))
        for (row, levels) in states.enumerated() {
            for (col, dark) in [true, false].enumerated() {
                let v = GlyphCell(frame: NSRect(x: CGFloat(col) * cell.width, y: CGFloat(row) * cell.height, width: cell.width, height: cell.height))
                v.levels = levels
                v.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                sheet.addSubview(v)
            }
        }
        save(render(sheet, scale: 8), to: path)
    }

    /// Renders into an sRGB context so alpha blending matches the screen.
    private static func render(_ view: NSView, scale: CGFloat) -> NSBitmapImageRep {
        let cg = CGContext(data: nil, width: Int(view.bounds.width * scale), height: Int(view.bounds.height * scale),
                           bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        cg.scaleBy(x: scale, y: scale)
        view.displayIgnoringOpacity(view.bounds, in: NSGraphicsContext(cgContext: cg, flipped: false))
        let rep = NSBitmapImageRep(cgImage: cg.makeImage()!)
        rep.size = view.bounds.size
        return rep
    }

    private static func save(_ rep: NSBitmapImageRep, to path: String) {
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }

    private final class FlippedView: NSView {
        var background: NSColor = .clear
        override var isFlipped: Bool { true }
        override func draw(_ dirtyRect: NSRect) { background.setFill(); bounds.fill() }
    }

    /// Mimics the menu bar tinting a template image (white 0.945 on dark, as measured for BatteryTime).
    private final class GlyphCell: NSView {
        var levels: [Double?] = []
        override func draw(_ dirtyRect: NSRect) {
            let dark = MenuStyle.isDark(effectiveAppearance)
            (dark ? NSColor(srgbRed: 38 / 255, green: 38 / 255, blue: 38 / 255, alpha: 1) : NSColor(srgbRed: 0.9, green: 0.9, blue: 0.9, alpha: 1)).setFill()
            bounds.fill()
            let image = MenuBarGlyph.image(levels)
            let rect = NSRect(x: (bounds.width - image.size.width) / 2, y: (bounds.height - image.size.height) / 2,
                              width: image.size.width, height: image.size.height)
            guard image.isTemplate else { return image.draw(in: rect) }
            let tint = dark ? NSColor(white: 1, alpha: 0.945) : NSColor(white: 0, alpha: 0.85)
            NSImage(size: image.size, flipped: false) { r in
                image.draw(in: r)
                tint.set()
                r.fill(using: .sourceAtop)
                return true
            }.draw(in: rect)
        }
    }
}
