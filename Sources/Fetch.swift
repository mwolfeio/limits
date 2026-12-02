import Foundation

/// Anthropic's endpoints, the ones Claude Code's own `/usage` uses. Not a public API: if Anthropic
/// changes them, this is the file to fix.
enum ClaudeAPI {
    static let usageURL = URL(string: "https://api.anthropic.com/api/oauth/usage")!
    static let profileURL = URL(string: "https://api.anthropic.com/api/oauth/profile")!
    static let tokenURL = URL(string: "https://platform.claude.com/v1/oauth/token")!
    /// Claude Code's public OAuth client id (the sign-in comes from `claude auth login`).
    static let clientID = "9d1c250a-e61b-44d9-88ed-5944d1962f5e"

    /// Also asks for the limit resets granted to the account (`cedar_ember`), as Claude Code does.
    static let usageWithResetsURL = URL(string: "https://api.anthropic.com/api/oauth/usage?cedar_ember=1")!

    /// The weekly limit, then per-model weekly limits (Fable, …), then the 5-hour limit if there is
    /// one; plus the resets left.
    static func usage(token: String) async throws -> (windows: [LimitWindow], resets: [ResetCount]) {
        let json: [String: Any]
        do {
            json = try await HTTP.getJSON(usageWithResetsURL, headers: headers(token))
        } catch UsageError.http(let code) where code == 400 || code == 403 {
            json = try await HTTP.getJSON(usageURL, headers: headers(token))
        }
        let week: TimeInterval = 7 * 86_400
        func window(_ key: String, _ name: String, _ length: TimeInterval) -> LimitWindow? {
            guard let o = json[key] as? [String: Any], let used = (o["utilization"] as? NSNumber)?.doubleValue else { return nil }
            return LimitWindow(name: name, usedPercent: used, resetsAt: (o["resets_at"] as? String).flatMap(HTTP.date), length: length)
        }
        var windows = [window("seven_day", "Weekly", week)].compactMap { $0 }
        // Per-model weekly limits arrive in `limits` as "weekly_scoped", named after the model.
        for limit in json["limits"] as? [[String: Any]] ?? [] where limit["kind"] as? String == "weekly_scoped" {
            guard let name = ((limit["scope"] as? [String: Any])?["model"] as? [String: Any])?["display_name"] as? String,
                  let used = (limit["percent"] as? NSNumber)?.doubleValue else { continue }
            windows.append(LimitWindow(name: name, usedPercent: used, resetsAt: (limit["resets_at"] as? String).flatMap(HTTP.date), length: week))
        }
        // Older answers give per-model limits their own keys.
        for (key, name) in [("seven_day_opus", "Opus"), ("seven_day_sonnet", "Sonnet")] where !windows.contains(where: { $0.name == name }) {
            if let w = window(key, name, week) { windows.append(w) }
        }
        if let w = window("five_hour", "5-Hour", 5 * 3600) { windows.append(w) }
        let model = windows.first { $0.name != "Weekly" && $0.name != "5-Hour" }?.name
        return (windows, resetCounts(json["cedar_ember"] as? [String: Any], model: model))
    }

    /// Limit resets granted to the account and not used yet. A grant that clears the weekly limit
    /// counts as a full reset; one that only clears a model's limit counts as that model's reset.
    private static func resetCounts(_ info: [String: Any]?, model: String?) -> [ResetCount] {
        guard let grants = info?["grants"] as? [[String: Any]] else { return [] }
        var full = 0, scoped: Int?
        for grant in grants where grant["paused"] as? Bool != true {
            if let ends = (grant["ends_at"] as? String).flatMap(HTTP.date), ends < Date() { continue }
            let left = (grant["resets_left"] as? NSNumber)?.intValue ?? 0
            if (grant["clears"] as? [String])?.contains("seven_day") == true { full += left } else { scoped = (scoped ?? 0) + left }
        }
        return [ResetCount(model: nil, available: full)] + (scoped.map { [ResetCount(model: model ?? "Model", available: $0)] } ?? [])
    }

    static func profile(token: String) async -> (email: String?, uuid: String?) {
        let json = try? await HTTP.getJSON(profileURL, headers: headers(token))
        let account = json?["account"] as? [String: Any]
        return (account?["email"] as? String, account?["uuid"] as? String)
    }

    /// Renews a sign-in Limits owns. The answer carries a new refresh token; the old one stops working.
    static func refresh(_ t: ClaudeTokens) async throws -> ClaudeTokens {
        guard let refresh = t.refreshToken else { throw UsageError.signedOut("Signed out. Remove and add it again.") }
        let body = "grant_type=refresh_token&refresh_token=\(HTTP.formEncode(refresh))&client_id=\(clientID)"
        let json = try await HTTP.postJSON(tokenURL, body: Data(body.utf8), contentType: "application/x-www-form-urlencoded")
        guard let access = json["access_token"] as? String else { throw UsageError.badResponse }
        var new = t
        new.accessToken = access
        new.refreshToken = (json["refresh_token"] as? String) ?? refresh
        new.expiresAt = (Date().timeIntervalSince1970 + ((json["expires_in"] as? NSNumber)?.doubleValue ?? 3600)) * 1000
        return new
    }

    /// Sent as Claude Code sends it (as CodexBar does too): the answer only lists the resets
    /// left to Claude Code itself.
    private static func headers(_ token: String) -> [String: String] {
        ["Authorization": "Bearer \(token)", "anthropic-beta": "oauth-2025-04-20", "User-Agent": "claude-cli/\(cliVersion) (external, cli)"]
    }

    /// The installed Claude Code's version, from where its launcher points ("…/versions/2.1.327").
    private static let cliVersion: String = {
        let target = (try? FileManager.default.destinationOfSymbolicLink(atPath: NSString(string: "~/.local/bin/claude").expandingTildeInPath)) ?? ""
        let last = URL(fileURLWithPath: target).lastPathComponent
        return last.first?.isNumber == true ? last : "2.1.0"
    }()
}

/// OpenAI's endpoints, the ones Codex's own status line uses. Not a public API either.
enum CodexAPI {
    static let usageURL = URL(string: "https://chatgpt.com/backend-api/wham/usage")!
    static let tokenURL = URL(string: "https://auth.openai.com/oauth/token")!
    /// Codex's public OAuth client id.
    static let clientID = "app_EMoamEEZ73f0CkXaXp7hrann"

    static func usage(token: String, accountId: String) async throws -> UsageSnapshot {
        let json = try await HTTP.getJSON(usageURL, headers: ["Authorization": "Bearer \(token)", "ChatGPT-Account-Id": accountId])
        let limits = json["rate_limit"] as? [String: Any]
        let windows: [LimitWindow] = ["primary_window", "secondary_window"].compactMap { key in
            guard let w = limits?[key] as? [String: Any], let used = (w["used_percent"] as? NSNumber)?.doubleValue else { return nil }
            let length = (w["limit_window_seconds"] as? NSNumber)?.doubleValue ?? 0
            return LimitWindow(name: LimitWindow.name(forLength: length), usedPercent: used,
                               resetsAt: (w["reset_at"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }, length: length)
        }.sorted { $0.length > $1.length }      // weekly first, like Claude's

        // Limit resets you can still use, and the credit balance.
        let resets = ((json["rate_limit_reset_credits"] as? [String: Any])?["available_count"] as? NSNumber)?.intValue
        var credits: String?
        if let c = json["credits"] as? [String: Any], c["has_credits"] as? Bool == true,
           c["unlimited"] as? Bool != true, let balance = Double(c["balance"] as? String ?? "") {
            credits = "\(balance.formatted(.number.precision(.fractionLength(0)))) credits"
        }
        return UsageSnapshot(email: json["email"] as? String, plan: Format.plan(json["plan_type"] as? String), windows: windows,
                             resets: resets.map { [ResetCount(model: nil, available: $0)] } ?? [], credits: credits)
    }

    /// Renews the sign-in in a Codex home that Limits owns, writing the new tokens back to auth.json.
    static func refresh(home: String) async throws {
        let url = URL(fileURLWithPath: home).appendingPathComponent("auth.json")
        guard var root = JSONObject.parse(try? Data(contentsOf: url)), var tokens = root["tokens"] as? [String: Any],
              let refresh = tokens["refresh_token"] as? String else { throw UsageError.signedOut("Signed out. Remove and add it again.") }
        let body = try JSONSerialization.data(withJSONObject: [
            "client_id": clientID, "grant_type": "refresh_token", "refresh_token": refresh, "scope": "openid profile email",
        ])
        let json = try await HTTP.postJSON(tokenURL, body: body, contentType: "application/json")
        guard let access = json["access_token"] as? String else { throw UsageError.badResponse }
        tokens["access_token"] = access
        for key in ["refresh_token", "id_token"] { if let v = json[key] { tokens[key] = v } }
        root["tokens"] = tokens
        root["last_refresh"] = ISO8601DateFormatter().string(from: Date())
        let data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted])
        try data.write(to: url, options: [.atomic])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

/// Fetches one account. Returns the snapshot and, when a saved sign-in was renewed, the updated
/// saved account to store. Only the running app may renew (`canRenew`): a renewal retires the old
/// refresh token, so two programs renewing the same sign-in would sign it out.
enum UsageFetcher {
    static func fetch(_ ref: AccountRef, canRenew: Bool = true) async -> (Result<UsageSnapshot, UsageError>, SavedAccount?) {
        do {
            switch ref.provider {
            case .claude: return try await claude(ref, canRenew: canRenew)
            case .codex: return (.success(try await codex(ref, canRenew: canRenew)), nil)
            case .cursor:
                guard let auth = ref.cliCursor else { throw UsageError.signedOut("Sign in to Cursor on this Mac.") }
                return (.success(try await CursorAPI.usage(auth)), nil)
            }
        } catch let e as UsageError {
            return (.failure(e), nil)
        } catch {
            return (.failure(.http(-1)), nil)
        }
    }

    private static let notRenewing = UsageError.signedOut("Needs renewing; the Limits app does that.")

    private static func claude(_ ref: AccountRef, canRenew: Bool) async throws -> (Result<UsageSnapshot, UsageError>, SavedAccount?) {
        var saved = ref.saved
        var renewed = false
        let tokens: ClaudeTokens
        if var own = saved?.claude {
            if own.needsRefresh {
                guard canRenew else { throw notRenewing }
                own = try await ClaudeAPI.refresh(own)
                saved?.claude = own
                renewed = true
            }
            tokens = own
        } else if let cli = ref.cliClaude {
            guard cli.expires > Date() else { throw UsageError.signedOut("Sign-in expired. Use Claude Code once to renew it.") }
            tokens = cli
        } else {
            throw UsageError.signedOut("Signed out. Remove and add it again.")
        }

        var token = tokens.accessToken
        let usage: (windows: [LimitWindow], resets: [ResetCount])
        do {
            usage = try await ClaudeAPI.usage(token: token)
        } catch UsageError.http(let code) where code == 401 {
            // Ours: it may have been revoked early, so renew once and try again. Claude Code's: wait for it.
            guard var own = saved?.claude, !renewed, canRenew else {
                throw UsageError.signedOut(saved == nil ? "Sign-in expired. Use Claude Code once to renew it." : "Signed out. Remove and add it again.")
            }
            own = try await ClaudeAPI.refresh(own)
            saved?.claude = own
            renewed = true
            token = own.accessToken
            usage = try await ClaudeAPI.usage(token: token)
        }
        var email = ref.email
        if email == nil { email = await ClaudeAPI.profile(token: token).email }
        if saved != nil, saved?.email == nil, let email { saved?.email = email; renewed = true }
        let snapshot = UsageSnapshot(email: email, plan: tokens.plan, windows: usage.windows, resets: usage.resets)
        return (.success(snapshot), renewed ? saved : nil)
    }

    private static func codex(_ ref: AccountRef, canRenew: Bool) async throws -> UsageSnapshot {
        let owned = ref.saved?.codexHome
        guard let home = owned ?? ref.cliCodexHome else { throw UsageError.signedOut("Signed out. Remove and add it again.") }
        if let owned, let auth = AccountStore.codexAuth(home: owned), let exp = auth.expires, exp.timeIntervalSinceNow < 5 * 60 {
            guard canRenew else { throw notRenewing }
            try await CodexAPI.refresh(home: owned)
        }
        guard let auth = AccountStore.codexAuth(home: home) else { throw UsageError.signedOut("Signed out. Remove and add it again.") }
        do {
            var snap = try await CodexAPI.usage(token: auth.access, accountId: auth.accountId)
            snap.email = snap.email ?? auth.email
            return snap
        } catch UsageError.http(401) {
            if let owned, canRenew {
                try await CodexAPI.refresh(home: owned)
                guard let again = AccountStore.codexAuth(home: owned) else { throw UsageError.badResponse }
                return try await CodexAPI.usage(token: again.access, accountId: again.accountId)
            }
            throw UsageError.signedOut("Sign-in expired. Use Codex once to renew it.")
        }
    }
}

enum HTTP {
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        return URLSession(configuration: config)
    }()

    static func getJSON(_ url: URL, headers: [String: String]) async throws -> [String: Any] {
        var req = URLRequest(url: url)
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        return try await send(req)
    }

    static func postJSON(_ url: URL, body: Data, contentType: String, headers: [String: String] = [:]) async throws -> [String: Any] {
        var req = URLRequest(url: url)
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        req.httpMethod = "POST"
        req.httpBody = body
        req.setValue(contentType, forHTTPHeaderField: "Content-Type")
        return try await send(req)
    }

    private static func send(_ request: URLRequest) async throws -> [String: Any] {
        var req = request
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if req.value(forHTTPHeaderField: "User-Agent") == nil { req.setValue("Limits/1.0 (macOS menu bar)", forHTTPHeaderField: "User-Agent") }
        let (data, response) = try await session.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 429 { throw UsageError.rateLimited }
        guard (200..<300).contains(status) else { throw UsageError.http(status) }
        guard let json = JSONObject.parse(data) else { throw UsageError.badResponse }
        return json
    }

    static func date(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }

    static func formEncode(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? s
    }
}
