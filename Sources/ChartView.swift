import AppKit

/// The chart at the top of the menu: how much of each service's weekly allowance is free across all
/// its accounts, over the past week (solid) and the next (dashed). The future assumes no more use,
/// so it steps up wherever an account's limit resets. Hover to read the values at any moment.
final class ChartView: MenuRowView {
    var data: ChartData? { didSet {
        setFrameSize(NSSize(width: frame.width, height: MenuStyle.chartHeight + legendExtra))
        needsDisplay = true
    } }
    private var legendExtra: CGFloat { (data?.series.count ?? 0) > 2 ? 20 : 0 }
    private var hoverIndex: Int? { didSet { if hoverIndex != oldValue { needsDisplay = true } } }

    init() {
        super.init(height: MenuStyle.chartHeight)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self))
    }

    private var plot: NSRect {
        NSRect(x: MenuStyle.inset, y: MenuStyle.chartPlotTop + legendExtra,
               width: bounds.width - 2 * MenuStyle.inset - MenuStyle.chartAxisWidth, height: MenuStyle.chartPlotHeight)
    }

    override func mouseEntered(with event: NSEvent) { track(event) }
    override func mouseMoved(with event: NSEvent) { track(event) }
    override func mouseExited(with event: NSEvent) { hoverIndex = nil }

    private func track(_ event: NSEvent) {
        guard let data else { return }
        let p = convert(event.locationInWindow, from: nil)
        guard plot.insetBy(dx: -6, dy: -10).contains(p) else { hoverIndex = nil; return }
        let f = min(max((p.x - plot.minX) / plot.width, 0), 1)
        hoverIndex = Int((f * CGFloat(data.count - 1)).rounded())
    }

    override func drawContent() {
        drawText("Available", font: MenuStyle.sectionFont, color: MenuStyle.secondaryText, x: MenuStyle.inset, baseline: MenuStyle.smallRowBaseline)
        guard let data, !data.series.isEmpty else { return }
        let p = plot
        let shown = hoverIndex ?? data.nowIndex
        func x(_ i: Int) -> CGFloat { p.minX + p.width * CGFloat(i) / CGFloat(data.count - 1) }
        func y(_ v: Double) -> CGFloat { p.maxY - p.height * CGFloat(min(max(v, 0), 100) / 100) }
        let nowX = x(data.nowIndex)

        drawLegend(data, at: shown)

        // The week ahead is a projection: a faint wash behind it, and a line at now.
        MenuStyle.chartFuture.setFill()
        NSRect(x: nowX, y: p.minY, width: p.maxX - nowX, height: p.height).fill()
        MenuStyle.separator.setFill()
        for v in [0.0, 50, 100] { NSRect(x: p.minX, y: (y(v) - 0.25).rounded(.down), width: p.width, height: 0.5).fill() }
        for (v, label) in [(100.0, "100%"), (50, "50%"), (0, "0%")] {
            drawText(label, font: MenuStyle.axisFont, color: MenuStyle.secondaryText, x: p.maxX + 5, baseline: y(v) + 3.5, maxWidth: MenuStyle.chartAxisWidth)
        }
        MenuStyle.chartNow.setFill()
        NSRect(x: nowX - 0.5, y: p.minY - 2, width: 1, height: p.height + 2).fill()

        // Each service: solid where it happened, dashed where it is projected. Gaps where unknown.
        for s in data.series {
            MenuStyle.seriesColor(s.provider).setStroke()
            for future in [false, true] {
                let path = NSBezierPath()
                path.lineWidth = 2
                path.lineJoinStyle = .round
                path.lineCapStyle = .round
                if future { path.setLineDash([4, 3], count: 2, phase: 0) }
                let range = future ? data.nowIndex..<data.count : 0..<(data.nowIndex + 1)
                var open = false
                for i in range {
                    guard let v = s.values[i] else { open = false; continue }
                    let pt = NSPoint(x: x(i), y: y(v))
                    if open { path.line(to: pt) } else { path.move(to: pt); open = true }
                }
                path.stroke()
            }
        }

        // Dots where the legend's values are read: now, or the hovered moment.
        if hoverIndex != nil {
            MenuStyle.chartNow.setFill()
            NSRect(x: x(shown) - 0.5, y: p.minY - 2, width: 1, height: p.height + 2).fill()
        }
        for s in data.series {
            guard let v = s.values[shown] else { continue }
            MenuStyle.seriesColor(s.provider).setFill()
            let d = MenuStyle.chartDot
            NSBezierPath(ovalIn: NSRect(x: x(shown) - d / 2, y: y(v) - d / 2, width: d, height: d)).fill()
        }

        drawTimeAxis(data, x: x, hovered: hoverIndex)
    }

    /// "● Claude Code 35%   ● Codex 99%", right-aligned on the title row.
    private func drawLegend(_ data: ChartData, at index: Int) {
        let font = MenuStyle.captionFont
        var baseline = MenuStyle.smallRowBaseline
        var right = bounds.width - MenuStyle.inset
        for (position, s) in data.series.reversed().enumerated() {
            if legendExtra > 0 && position == 1 { baseline += 20; right = bounds.width - MenuStyle.inset }
            let value = s.values[index].map(Format.percent) ?? "–"
            let label = s.provider.chartTitle + " "
            drawTextRight(value, font: font, color: MenuStyle.primaryText, right: right, baseline: baseline)
            right -= textWidth(value, font: font)
            drawTextRight(label, font: font, color: MenuStyle.secondaryText, right: right, baseline: baseline)
            right -= textWidth(label, font: font) + 4
            let d = MenuStyle.chartLegendDot
            MenuStyle.seriesColor(s.provider).setFill()
            NSBezierPath(ovalIn: NSRect(x: right - d, y: baseline - 4 - d / 2, width: d, height: d)).fill()
            right -= d + 12
        }
    }

    /// One letter per day ("W" for Wednesday), today's in full ink; while hovering, the hovered time instead.
    private func drawTimeAxis(_ data: ChartData, x: (Int) -> CGFloat, hovered: Int?) {
        let baseline = plot.maxY + MenuStyle.chartAxisGap
        if let hovered {
            let text = Format.when(data.time(at: hovered), now: data.now)
            let w = textWidth(text, font: MenuStyle.axisFont)
            let left = min(max(x(hovered) - w / 2, plot.minX), plot.maxX - w)
            drawText(text, font: MenuStyle.axisFont, color: MenuStyle.primaryText, x: left, baseline: baseline, maxWidth: w + 1)
            return
        }
        let cal = Calendar.current
        let letters = cal.veryShortWeekdaySymbols
        var day = cal.startOfDay(for: data.start)
        while day < data.end {
            let next = cal.date(byAdding: .day, value: 1, to: day)!
            let from = max(day, data.start), to = min(next, data.end)
            if to.timeIntervalSince(from) > 0.6 * 86_400 {
                let mid = from.addingTimeInterval(to.timeIntervalSince(from) / 2)
                let i = Int(mid.timeIntervalSince(data.start) / ChartData.step)
                let today = cal.isDate(day, inSameDayAs: data.now)
                let text = letters[cal.component(.weekday, from: day) - 1]
                let font = today ? NSFont.systemFont(ofSize: MenuStyle.axisFont.pointSize, weight: .semibold) : MenuStyle.axisFont
                let w = textWidth(text, font: font)
                drawText(text, font: font, color: today ? MenuStyle.primaryText : MenuStyle.secondaryText,
                         x: x(i) - w / 2, baseline: baseline, maxWidth: w + 1)
            }
            day = next
        }
    }
}
