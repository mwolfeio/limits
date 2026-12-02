import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let menu = NSMenu()
    private let addItem = NSMenuItem(title: "Add Account", action: nil, keyEquivalent: "")
    private var chart: ChartView?
    private var rows: [String: AccountRowView] = [:]
    private var shownIds: [String]?                 // accounts the menu was built for
    private var quitItem: NSMenuItem?

    private var saved = AccountStore.load()
    private var refs: [AccountRef] = []
    private var lastGood: [String: UsageSnapshot] = [:]
    private var problems: [String: UsageError] = [:]
    private var retryAfter: [String: Date] = [:]
    private var updated: Date?
    private var refreshing = false
    private var refreshAgain = false
    private var signingIn: Provider?
    private var history = History.load()
    private var seededCodexHistory = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.autosaveName = "Limits"
        statusItem.button?.imagePosition = .imageOnly
        statusItem.button?.setAccessibilityTitle("Usage Limits")
        statusItem.button?.image = MenuBarGlyph.image([])

        menu.delegate = self
        menu.autoenablesItems = false
        menu.minimumWidth = MenuStyle.width
        menu.showsStateColumn = false
        statusItem.menu = menu

        // "Add Account" opens a submenu on hover, so it is a regular menu item (AppKit draws it and
        // its arrow, matching Apple's own rows) rather than a custom view.
        let choices = NSMenu()
        choices.showsStateColumn = false
        for provider in Provider.allCases {
            let item = NSMenuItem(title: provider.addTitle, action: #selector(addAccount(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = provider.rawValue
            item.image = NSImage(systemSymbolName: provider.symbol, accessibilityDescription: nil)
            choices.addItem(item)
        }
        addItem.submenu = choices
        render()
        refresh()

        repeatEvery(Limits.refreshInterval) { $0.refresh() }
        repeatEvery(30) { $0.render() }               // countdowns and the chart's "now"
    }

    private func repeatEvery(_ seconds: TimeInterval, _ action: @escaping (AppDelegate) -> Void) {
        let timer = Timer(timeInterval: seconds, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { if let self { action(self) } }
        }
        timer.tolerance = seconds / 10
        RunLoop.main.add(timer, forMode: .common)
    }

    // MARK: Refreshing

    private func refresh(force: Bool = false) {
        guard !refreshing else { refreshAgain = true; return }
        refreshing = true
        let saved = self.saved
        Task {
            refs = await Task.detached { AccountStore.refs(saved: saved) }.value
            if !seededCodexHistory, let codex = refs.first(where: { $0.provider == .codex && $0.cliCodexHome != nil }) {
                seededCodexHistory = true
                let before = history
                history = await Task.detached {
                    var h = before
                    h.seedFromCodexLogs(accountId: codex.id, now: Date())
                    return h
                }.value
            }
            render()
            let due = refs.filter { force || (retryAfter[$0.id] ?? .distantPast) <= Date() }
            await withTaskGroup(of: (String, Result<UsageSnapshot, UsageError>, SavedAccount?).self) { group in
                for ref in due {
                    group.addTask {
                        let (result, renewed) = await UsageFetcher.fetch(ref)
                        return (ref.id, result, renewed)
                    }
                }
                for await (id, result, renewed) in group { apply(id, result, renewed) }
            }
            history.save()
            updated = Date()
            refreshing = false
            if refreshAgain { refreshAgain = false; refresh(force: true) }
        }
    }

    private func apply(_ id: String, _ result: Result<UsageSnapshot, UsageError>, _ renewed: SavedAccount?) {
        if let renewed, let i = saved.firstIndex(where: { $0.id == renewed.id }) {
            saved[i] = renewed
            AccountStore.save(saved)
        }
        switch result {
        case .success(let snapshot):
            lastGood[id] = snapshot
            if let weekly = snapshot.weekly { history.record(id, weekly, at: Date()) }
            problems[id] = nil
            retryAfter[id] = nil
        case .failure(let error):
            problems[id] = error
            if case .rateLimited = error { retryAfter[id] = Date().addingTimeInterval(Limits.rateLimitBackoff) }
        }
        render()
    }

    // MARK: Menu

    private func render() {
        let ids = refs.map(\.id)
        if ids != shownIds { buildMenu(ids) }
        let now = Date()
        for ref in refs { rows[ref.id]?.model = model(for: ref); rows[ref.id]?.now = now }

        chart?.data = ChartData.make(accounts: refs.map { ($0.provider, $0.id, lastGood[$0.id]?.weekly) }, history: history, now: now)

        var levels: [Double?] = []
        for provider in Provider.allCases {
            let accounts = refs.filter { $0.provider == provider }
            let weekly = accounts.compactMap { lastGood[$0.id]?.weekly?.usedPercent }
            if !accounts.isEmpty { levels.append(weekly.isEmpty ? nil : weekly.reduce(0, +) / Double(weekly.count)) }
        }
        statusItem.button?.image = MenuBarGlyph.image(levels)
        statusItem.button?.setAccessibilityValue(zip(Provider.allCases.filter { p in refs.contains { $0.provider == p } }, levels)
            .map { "\($0.title) \($1.map(Format.percent) ?? "unknown") used" }.joined(separator: ", "))

        addItem.title = signingIn.map { "Signing In to \($0.title)… Finish in Your Browser" } ?? "Add Account"
        addItem.isEnabled = signingIn == nil
    }

    private func model(for ref: AccountRef) -> AccountRowView.Model {
        let snapshot = lastGood[ref.id]
        let problem = problems[ref.id]
        return .init(provider: ref.provider, name: snapshot?.email ?? ref.email ?? "\(ref.provider.title) account",
                     isCurrent: ref.isCurrent, windows: snapshot?.windows ?? [], resets: snapshot?.resets ?? [],
                     credits: snapshot?.credits, note: problem?.description ?? snapshot?.note ?? (snapshot == nil ? "Checking…" : nil),
                     noteIsProblem: problem != nil)
    }

    private func buildMenu(_ ids: [String]) {
        shownIds = ids
        menu.removeAllItems()
        rows = [:]
        quitItem = nil

        // A fresh chart view each time: a view moved to a new menu item can stop drawing.
        let chart = ChartView()
        self.chart = chart
        let chartItem = NSMenuItem()                  // enabled, so the chart gets hover events
        chartItem.view = chart
        menu.addItem(chartItem)

        for provider in Provider.allCases {
            add(SeparatorView())
            add(SmallTextView(provider.title), title: provider.title)
            let accounts = refs.filter { $0.provider == provider }
            if accounts.isEmpty { add(SmallTextView("No Accounts", font: MenuStyle.smallFont), title: "No Accounts") }
            for ref in accounts {
                let row = AccountRowView(model(for: ref))
                rows[ref.id] = row
                add(row, title: ref.email ?? provider.title, action: #selector(accountClicked(_:))).representedObject = ref.id
            }
        }
        add(SeparatorView())
        menu.addItem(addItem)
    }

    @discardableResult
    private func add(_ view: MenuRowView, title: String = "", action: Selector? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.view = view
        item.isEnabled = action != nil
        menu.addItem(item)
        return item
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        if (updated ?? .distantPast).timeIntervalSinceNow < -Limits.staleOnOpen { refresh() }
        render()

        // Like Apple's menus, no Quit item; hold Option while opening to get one.
        let wantsQuit = NSEvent.modifierFlags.contains(.option)
        if wantsQuit, quitItem == nil {
            quitItem = add(PlainRowView("Quit Limits"), title: "Quit Limits", action: #selector(quit))
        } else if !wantsQuit, let item = quitItem {
            menu.removeItem(item)
            quitItem = nil
        }
    }

    // MARK: Actions

    /// Click: open that service's usage page. Option-click: remove the account.
    @objc private func accountClicked(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let ref = refs.first(where: { $0.id == id }) else { return }
        if NSEvent.modifierFlags.contains(.option) { remove(ref) } else { NSWorkspace.shared.open(ref.provider.usagePage) }
    }

    @objc private func addAccount(_ sender: NSMenuItem) {
        guard signingIn == nil, let raw = sender.representedObject as? String, let provider = Provider(rawValue: raw) else { return }
        if provider == .cursor {
            NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications/Cursor.app"))
            show("Connect Cursor / Grok", "Sign in to Cursor on this Mac. Limits automatically reads that account and its Grok Bot allowance. Open this menu again to refresh.")
            refresh(force: true)
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Add a \(provider.title) Account"
        alert.informativeText = "Your browser will open. Sign in with the account you want to add.\n\n"
            + "If the browser is already signed in to a different account, switch to the right one there first."
        alert.addButton(withTitle: "Continue")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        signingIn = provider
        render()
        Task {
            do {
                store(try await provider == .claude ? SignIn.addClaude() : SignIn.addCodex())
            } catch {
                show("Couldn't Add the Account", "\(error)")
            }
            signingIn = nil
            refresh(force: true)
        }
    }

    private func store(_ account: SavedAccount) {
        if let i = saved.firstIndex(where: { $0.id == account.id }) {
            if let old = saved[i].codexHome, old != account.codexHome { removeCodexHome(old) }
            saved[i] = account
        } else {
            saved.append(account)
        }
        AccountStore.save(saved)
    }

    private func remove(_ ref: AccountRef) {
        NSApp.activate(ignoringOtherApps: true)
        guard let account = ref.saved else {
            return show("This Is \(ref.provider.title)'s Own Sign-In",
                        "It shows here while \(ref.provider.title) on this Mac is signed in to it. Limits doesn't change it.")
        }
        let alert = NSAlert()
        alert.messageText = "Remove \(ref.email ?? "This Account")?"
        alert.informativeText = "Limits forgets its sign-in for this account. \(ref.provider.title) itself isn't changed."
        alert.addButton(withTitle: "Remove")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        saved.removeAll { $0.id == account.id }
        if let home = account.codexHome { removeCodexHome(home) }
        AccountStore.save(saved)
        lastGood[ref.id] = nil
        problems[ref.id] = nil
        refresh(force: true)
    }

    /// Only ever deletes folders Limits made itself.
    private func removeCodexHome(_ path: String) {
        guard URL(fileURLWithPath: path).standardized.path.hasPrefix(AccountStore.codexHomes.standardized.path + "/") else { return }
        try? FileManager.default.removeItem(atPath: path)
    }

    private func show(_ title: String, _ text: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.runModal()
    }

    @objc private func quit() { NSApp.terminate(nil) }
}
