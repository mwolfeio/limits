import AppKit

/// Base for every row in the menu (same as StayAwake / BatteryTime). Rows draw their own hover
/// highlight and forward clicks to the menu item's action.
class MenuRowView: NSView {
    /// Set by snapshots to render the hover state without a live menu.
    var forceHighlight = false
    var isInteractive: Bool { false }

    init(height: CGFloat) {
        super.init(frame: NSRect(x: 0, y: 0, width: MenuStyle.width, height: height))
        autoresizingMask = [.width]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    var isHighlighted: Bool {
        forceHighlight || (isInteractive && enclosingMenuItem?.isHighlighted == true && enclosingMenuItem?.isEnabled == true)
    }

    override func draw(_ dirtyRect: NSRect) {
        if isHighlighted {
            MenuStyle.highlight.setFill()
            let r = MenuStyle.highlightRadius
            NSBezierPath(roundedRect: bounds.insetBy(dx: MenuStyle.highlightInsetX, dy: 0), xRadius: r, yRadius: r).fill()
        }
        drawContent()
    }

    func drawContent() {}

    override func mouseUp(with event: NSEvent) {
        guard isInteractive, let item = enclosingMenuItem, item.isEnabled, let menu = item.menu else { return }
        menu.cancelTracking()
        menu.performActionForItem(at: menu.index(of: item))
    }

    // MARK: Text

    private func attributes(_ font: NSFont, _ color: NSColor) -> [NSAttributedString.Key: Any] {
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byTruncatingTail
        return [.font: font, .foregroundColor: color, .paragraphStyle: para]
    }

    private static let layout = NSLayoutManager()

    /// Draws one line so that its baseline sits exactly at `baseline`.
    func drawText(_ text: String, font: NSFont, color: NSColor, x: CGFloat, baseline: CGFloat, maxWidth: CGFloat? = nil) {
        let width = maxWidth ?? (bounds.width - MenuStyle.inset - x)
        guard width > 4 else { return }
        let rect = NSRect(x: x, y: baseline - Self.layout.defaultBaselineOffset(for: font), width: width,
                          height: Self.layout.defaultLineHeight(for: font))
        (text as NSString).draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attributes(font, color))
    }

    func drawTextRight(_ text: String, font: NSFont, color: NSColor, right: CGFloat, baseline: CGFloat) {
        let width = textWidth(text, font: font)
        drawText(text, font: font, color: color, x: right - width, baseline: baseline, maxWidth: width + 1)
    }

    func textWidth(_ text: String, font: NSFont) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }
}

final class SeparatorView: MenuRowView {
    init() { super.init(height: MenuStyle.separatorHeight) }

    override func drawContent() {
        MenuStyle.separator.setFill()
        NSRect(x: MenuStyle.inset, y: MenuStyle.separatorLineY, width: bounds.width - 2 * MenuStyle.inset, height: 1).fill()
    }
}

/// Section header ("Claude Code"), with an optional value on the right.
/// Also used, in the regular weight, for notes like "No Codex Accounts".
final class SmallTextView: MenuRowView {
    var text: String { didSet { if text != oldValue { needsDisplay = true } } }
    var rightText = "" { didSet { if rightText != oldValue { needsDisplay = true } } }
    let font: NSFont

    init(_ text: String, font: NSFont = MenuStyle.sectionFont) {
        self.text = text
        self.font = font
        super.init(height: MenuStyle.smallRowHeight)
    }

    override func drawContent() {
        let right = bounds.width - MenuStyle.inset
        drawText(text, font: font, color: MenuStyle.secondaryText, x: MenuStyle.inset, baseline: MenuStyle.smallRowBaseline)
        drawTextRight(rightText, font: MenuStyle.smallFont, color: MenuStyle.secondaryText, right: right, baseline: MenuStyle.smallRowBaseline)
    }
}

/// "Quit Limits" and other plain clickable rows.
final class PlainRowView: MenuRowView {
    let text: String
    init(_ text: String) {
        self.text = text
        super.init(height: MenuStyle.rowHeight)
    }

    override var isInteractive: Bool { true }

    override func drawContent() {
        drawText(text, font: MenuStyle.rowFont, color: MenuStyle.primaryText, x: MenuStyle.inset, baseline: MenuStyle.rowBaseline)
    }
}

/// One account: a circular badge (blue when it is the account this Mac's Claude Code or Codex is
/// signed into right now) and its email. Then a line per limit (the weekly one, a model's own weekly
/// limit such as Fable, the 5-hour one): its name, a bar that fills up as it is used, and the time
/// until it resets. Hovering the account swaps the times for the % used (and shows Codex credits).
/// Last, the limit resets left as a segmented bar, and anything that went wrong.
final class AccountRowView: MenuRowView {
    struct Model: Equatable {
        var provider: Provider
        var name: String
        var isCurrent: Bool
        var windows: [LimitWindow]
        var resets: [ResetCount] = []
        var credits: String?
        var note: String?             // what went wrong, or "Checking…"
        var noteIsProblem = false
    }

    var model: Model {
        didSet {
            guard model != oldValue else { return }
            setFrameSize(NSSize(width: frame.width, height: Self.height(for: model)))
            needsDisplay = true
        }
    }
    /// Keeps the countdowns current without a fetch.
    var now = Date() { didSet { needsDisplay = true } }

    init(_ model: Model) {
        self.model = model
        super.init(height: Self.height(for: model))
    }

    override var isInteractive: Bool { true }

    static func height(for m: Model) -> CGFloat {
        let lines = m.windows.count + (m.resets.isEmpty ? 0 : 1)
        return (lines == 0 ? MenuStyle.accountNoBarsY : MenuStyle.accountFirstBarY) + CGFloat(lines) * MenuStyle.accountWindowHeight
            + (m.note == nil ? 0 : MenuStyle.accountNoteHeight) + MenuStyle.accountBottomPadding
    }

    override func drawContent() {
        let left = MenuStyle.badgeLabelX
        let right = bounds.width - MenuStyle.inset
        let hovering = isHighlighted

        drawBadge()

        // Line 1: email … and, while hovering, Codex's credits.
        let extra = hovering ? model.credits ?? "" : ""
        let extraWidth = extra.isEmpty ? 0 : textWidth(extra, font: MenuStyle.smallFont) + 10
        drawTextRight(extra, font: MenuStyle.smallFont, color: MenuStyle.secondaryText, right: right, baseline: MenuStyle.badgeLabelBaseline)
        drawText(model.name, font: MenuStyle.rowFont, color: MenuStyle.primaryText, x: left,
                 baseline: MenuStyle.badgeLabelBaseline, maxWidth: right - left - extraWidth)

        // A line per limit: "Weekly  ▓▓▓▓▓▓▓░░  5d 10h" ("89%" while hovering).
        let barFrom = left + MenuStyle.accountLabelWidth, barTo = right - MenuStyle.accountValueWidth
        var y = model.windows.isEmpty && model.resets.isEmpty ? MenuStyle.accountNoBarsY : MenuStyle.accountFirstBarY
        for window in model.windows {
            let baseline = y + MenuStyle.accountLineBaseline
            drawText(window.name, font: MenuStyle.captionFont, color: MenuStyle.secondaryText, x: left, baseline: baseline,
                     maxWidth: MenuStyle.accountLabelWidth)
            let value = hovering || window.resetsAt == nil ? Format.percent(window.usedPercent) : Format.countdown(window.resetsAt, now: now)
            drawTextRight(value, font: MenuStyle.captionFont, color: MenuStyle.secondaryText, right: right, baseline: baseline)
            drawBar(window.usedPercent, y: baseline - 3.5 - MenuStyle.accountBarHeight / 2, from: barFrom, to: barTo)
            y += MenuStyle.accountWindowHeight
        }

        // "Resets  ▮▯▯": one pill per reset, filled while still available, at least three. Claude's
        // model-only resets (Fable) follow as their own group, introduced by the model's name.
        if !model.resets.isEmpty {
            let baseline = y + MenuStyle.accountLineBaseline
            let barY = baseline - 3.5 - MenuStyle.accountBarHeight / 2
            drawText("Resets", font: MenuStyle.captionFont, color: MenuStyle.secondaryText, x: left, baseline: baseline,
                     maxWidth: MenuStyle.accountLabelWidth)
            let groupGap: CGFloat = 10
            let names = model.resets.dropFirst().map { textWidth($0.model ?? "", font: MenuStyle.captionFont) + 4 }
            let share = (barTo - barFrom - names.reduce(0, +) - groupGap * CGFloat(model.resets.count - 1)) / CGFloat(model.resets.count)
            var x = barFrom
            for (i, group) in model.resets.enumerated() {
                if i > 0 {
                    x += groupGap
                    drawText(group.model ?? "", font: MenuStyle.captionFont, color: MenuStyle.secondaryText, x: x, baseline: baseline, maxWidth: names[i - 1])
                    x += names[i - 1]
                }
                drawSegments(available: group.available, x: x, width: share, y: barY)
                x += share
            }
            y += MenuStyle.accountWindowHeight
        }

        if let note = model.note {
            drawText(note, font: MenuStyle.captionFont, color: model.noteIsProblem ? .systemOrange : MenuStyle.secondaryText,
                     x: left, baseline: y + MenuStyle.accountNoteBaseline)
        }
    }

    private func drawSegments(available: Int, x: CGFloat, width: CGFloat, y: CGFloat) {
        let count = max(MenuStyle.resetPillsMinimum, available)
        let h = MenuStyle.accountBarHeight, gap = MenuStyle.resetPillGap
        let w = (width - gap * CGFloat(count - 1)) / CGFloat(count)
        for i in 0..<count {
            (i < available ? MenuStyle.resetAvailable : MenuStyle.barTrack).setFill()
            NSBezierPath(roundedRect: NSRect(x: x + CGFloat(i) * (w + gap), y: y, width: w, height: h), xRadius: h / 2, yRadius: h / 2).fill()
        }
    }

    private func drawBadge() {
        let d = MenuStyle.badgeDiameter
        let circle = NSRect(x: MenuStyle.inset, y: MenuStyle.badgeTop, width: d, height: d)
        (model.isCurrent ? MenuStyle.badgeOn : MenuStyle.badgeOff).setFill()
        NSBezierPath(ovalIn: circle).fill()

        let config = NSImage.SymbolConfiguration(pointSize: MenuStyle.badgeSymbolSize, weight: .semibold)
            .applying(.init(paletteColors: [model.isCurrent ? MenuStyle.badgeOnGlyph : MenuStyle.badgeOffGlyph]))
        if let glyph = NSImage(systemSymbolName: model.provider.symbol, accessibilityDescription: nil)?.withSymbolConfiguration(config) {
            let size = glyph.size
            glyph.draw(in: NSRect(x: circle.midX - size.width / 2, y: circle.midY - size.height / 2, width: size.width, height: size.height),
                       from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }

    private func drawBar(_ used: Double, y: CGFloat, from x0: CGFloat, to x1: CGFloat) {
        let h = MenuStyle.accountBarHeight
        let track = NSRect(x: x0, y: y, width: x1 - x0, height: h)
        let path = NSBezierPath(roundedRect: track, xRadius: h / 2, yRadius: h / 2)
        MenuStyle.barTrack.setFill()
        path.fill()
        let w = track.width * CGFloat(min(used, 100) / 100)
        guard w > 0 else { return }
        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        MenuStyle.barColor(used: used).setFill()
        NSRect(x: x0, y: y, width: max(w, h), height: h).fill()
        NSGraphicsContext.restoreGraphicsState()
    }
}

/// The menu bar icon: one small pill per service (Claude Code on top, Codex below), drawn like
/// the battery glyph. It fills up with how much of the week is used across all that service's
/// accounts. Template ink normally, yellow when getting full, red when nearly out.
enum MenuBarGlyph {
    static let canvas = NSSize(width: 19, height: 13)
    static let barHeight: CGFloat = 5
    static let gap: CGFloat = 2.5
    static let emptyAlpha: CGFloat = 0.48

    /// `levels`: percent used per service, in menu order; nil = no data yet for that service.
    static func image(_ levels: [Double?]) -> NSImage {
        let bars = levels.isEmpty ? [nil] : levels
        let gap: CGFloat = bars.count > 2 ? 2 : Self.gap
        let barHeight = min(Self.barHeight, (canvas.height - CGFloat(bars.count - 1) * gap) / CGFloat(bars.count))
        let colored = bars.contains { ($0 ?? 0) >= Limits.yellowUsed }
        let image = NSImage(size: canvas, flipped: true) { _ in
            let dark = MenuStyle.isDark(NSAppearance.currentDrawing())
            let ink: NSColor = colored ? (dark ? NSColor(white: 1, alpha: 0.945) : NSColor(white: 0, alpha: 0.85)) : .black
            let total = CGFloat(bars.count) * barHeight + CGFloat(bars.count - 1) * gap
            var y = (canvas.height - total) / 2
            for level in bars {
                let rect = NSRect(x: 0.5, y: y, width: canvas.width - 1, height: barHeight)
                let path = NSBezierPath(roundedRect: rect, xRadius: barHeight / 2, yRadius: barHeight / 2)
                ink.withAlphaComponent(ink.alphaComponent * emptyAlpha).setFill()
                path.fill()
                if let level, level > 0 {
                    NSGraphicsContext.saveGraphicsState()
                    path.addClip()
                    (level >= Limits.yellowUsed ? MenuStyle.barColor(used: level) : ink).setFill()
                    NSRect(x: rect.minX, y: y, width: max(barHeight, rect.width * CGFloat(min(level, 100) / 100)), height: barHeight).fill()
                    NSGraphicsContext.restoreGraphicsState()
                }
                y += barHeight + gap
            }
            return true
        }
        image.isTemplate = !colored
        return image
    }
}
