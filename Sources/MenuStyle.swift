import AppKit

/// Same measurements as BatteryTime (../batterytime), which took them from Apple's own battery
/// menu on macOS 27.2. Change them here, not in the views.
enum MenuStyle {
    // Menu chrome is drawn by NSMenu itself (5 pt top/bottom padding on macOS 27).
    static let width: CGFloat = 308
    static let inset: CGFloat = 14                 // text, badges and separators, both edges

    // Title block: "Battery" / "11%", then "Power Source: Battery" / time estimate.
    static let headerHeight: CGFloat = 50
    static let titleBaseline: CGFloat = 21
    static let subtitleBaseline: CGFloat = 45.5

    // Separators: 11 pt tall item, 1 pt line 5 pt from its top.
    static let separatorHeight: CGFloat = 11
    static let separatorLineY: CGFloat = 5

    // "Energy Mode" / "Using Significant Energy" headers and the "No Apps…" note.
    static let smallRowHeight: CGFloat = 22
    static let smallRowBaseline: CGFloat = 15.5

    // Energy Mode rows with circular badges.
    static let badgeRowHeight: CGFloat = 32
    static let badgeDiameter: CGFloat = 26
    static let badgeTop: CGFloat = 3
    static let badgeLabelX: CGFloat = 48
    static let badgeLabelBaseline: CGFloat = 21

    static let badgeSymbolSize: CGFloat = 12      // SF Symbol point size inside a badge
    static let menuBarSymbolSize: CGFloat = 14.5  // SF Symbol point size in the menu bar

    // Plain rows ("Battery Settings…").
    static let rowHeight: CGFloat = 24
    static let rowBaseline: CGFloat = 16

    // Account rows (Limits only): badge and name line as on the Energy Mode rows, then one line
    // per limit: its name, a 4 pt bar, and the % used.
    static let accountFirstBarY: CGFloat = 31      // top of the first limit line
    static let accountNoBarsY: CGFloat = 29        // where the note starts when there are no bars
    static let accountWindowHeight: CGFloat = 17   // one limit line
    static let accountLineBaseline: CGFloat = 12   // within a limit line
    static let accountBarHeight: CGFloat = 4
    static let accountLabelWidth: CGFloat = 56     // "Weekly", "Fable", "5-Hour"
    static let accountValueWidth: CGFloat = 42     // "5d 10h", or "100%" while hovering
    static let resetPillsMinimum = 3
    static let resetPillGap: CGFloat = 3
    static let accountNoteHeight: CGFloat = 16
    static let accountNoteBaseline: CGFloat = 12
    static let accountBottomPadding: CGFloat = 6

    // The chart at the top (Limits only).
    static let chartPlotTop: CGFloat = 28
    static let chartPlotHeight: CGFloat = 78
    static let chartAxisWidth: CGFloat = 30        // "100%" labels right of the plot
    static let chartAxisGap: CGFloat = 14          // plot bottom → day letters' baseline
    static let chartHeight: CGFloat = 28 + 78 + 22
    static let chartDot: CGFloat = 6
    static let chartLegendDot: CGFloat = 7
    static let axisFont = NSFont.systemFont(ofSize: 10)

    // Hover highlight (not visible in the references; inferred from macOS 27 menus).
    static let highlightInsetX: CGFloat = 5
    static let highlightRadius: CGFloat = 10

    // Fonts.
    static let titleFont = NSFont.systemFont(ofSize: 13, weight: .semibold)
    static let rowFont = NSFont.systemFont(ofSize: 13)
    static let smallFont = NSFont.systemFont(ofSize: 12)
    static let sectionFont = NSFont.systemFont(ofSize: 12, weight: .semibold)
    static let captionFont = NSFont.systemFont(ofSize: 11)

    // Colours. Dark values are calibrated to the reference (sRGB, menu background #1F1F1F);
    // light mode uses the matching system colours (no light reference was available).
    static let primaryText = dynamic(dark: NSColor(white: 1, alpha: 0.90), light: .labelColor)
    static let secondaryText = dynamic(dark: NSColor(white: 1, alpha: 0.375), light: .secondaryLabelColor)
    static let separator = dynamic(dark: NSColor(white: 1, alpha: 0.09), light: .separatorColor)
    static let highlight = dynamic(dark: NSColor(white: 1, alpha: 0.10), light: NSColor(white: 0, alpha: 0.07))
    static let badgeOff = NSColor.quaternaryLabelColor
    static let badgeOffGlyph = secondaryText
    static let badgeOnGlyph = NSColor.white
    /// Selected badge: #0091FF in the reference, i.e. systemBlue. Follows a custom accent colour if one is set.
    static let badgeOn: NSColor = UserDefaults.standard.object(forKey: "AppleAccentColor") == nil ? .systemBlue : .controlAccentColor

    /// Usage bars: an empty track that fills up in full ink as the limit is used, yellow when
    /// getting full and red when nearly out (thresholds in `Limits`).
    static let barTrack = dynamic(dark: NSColor(white: 1, alpha: 0.14), light: NSColor(white: 0, alpha: 0.10))
    static let barInk = dynamic(dark: NSColor(white: 1, alpha: 0.85), light: NSColor(white: 0, alpha: 0.72))
    /// A reset still available: the accent blue of a selected badge, so it doesn't read as usage.
    static let resetAvailable = badgeOn

    /// Chart series, by service: slots 1 and 2 of the dataviz skill's validated categorical palette,
    /// each with its own dark-mode step. Claude Code takes the orange, Codex the blue.
    static let claudeSeries = dynamic(dark: hex(0xD95926), light: hex(0xEB6834))
    static let codexSeries = dynamic(dark: hex(0x3987E5), light: hex(0x2A78D6))
    static func seriesColor(_ p: Provider) -> NSColor { p == .cursor ? .systemGreen : p == .claude ? claudeSeries : codexSeries }
    static let chartFuture = dynamic(dark: NSColor(white: 1, alpha: 0.035), light: NSColor(white: 0, alpha: 0.03))
    static let chartNow = dynamic(dark: NSColor(white: 1, alpha: 0.35), light: NSColor(white: 0, alpha: 0.3))

    private static func hex(_ v: Int) -> NSColor {
        NSColor(srgbRed: CGFloat(v >> 16 & 0xFF) / 255, green: CGFloat(v >> 8 & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }

    static func barColor(used: Double) -> NSColor {
        used >= Limits.redUsed ? .systemRed : used >= Limits.yellowUsed ? .systemYellow : barInk
    }

    static func isDark(_ appearance: NSAppearance) -> Bool {
        appearance.bestMatch(from: [.darkAqua, .aqua, .vibrantDark, .vibrantLight, .accessibilityHighContrastDarkAqua, .accessibilityHighContrastAqua]).map {
            [.darkAqua, .vibrantDark, .accessibilityHighContrastDarkAqua].contains($0)
        } ?? false
    }

    private static func dynamic(dark: NSColor, light: NSColor) -> NSColor {
        NSColor(name: nil) { isDark($0) ? dark : light }
    }
}
