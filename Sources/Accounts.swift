import Foundation

/// Claude Code's sign-in, in the shape Claude Code keeps it (`claudeAiOauth`).
struct ClaudeTokens: Codable, Equatable {
    var accessToken: String
    var refreshToken: String?
    var expiresAt: Double                 // milliseconds since 1970
    var subscriptionType: String?
    var rateLimitTier: String?

    var expires: Date { Date(timeIntervalSince1970: expiresAt / 1000) }
    var needsRefresh: Bool { expires.timeIntervalSinceNow < 5 * 60 }

    /// "default_claude_max_20x" → "Max 20x"; falls back to "max" → "Max".
    var plan: String? {
        if let tier = rateLimitTier, let r = tier.range(of: "claude_") { return Format.plan(String(tier[r.upperBound...])) }
        return Format.plan(subscriptionType)
    }
}

/// An account added with "Add … Account…". Its sign-in was made for Limits alone, so Limits can
/// renew it without signing Claude Code or Codex out.
struct SavedAccount: Codable, Equatable {
    var provider: Provider
    var accountId: String                 // Claude account UUID, or ChatGPT account id
    var email: String?
    var claude: ClaudeTokens?             // Claude: the tokens themselves
    var codexHome: String?                // Codex: a CODEX_HOME folder whose auth.json Limits owns

    var id: String { "\(provider.rawValue):\(accountId)" }
}

/// One account to show: a saved one, the one Claude Code / Codex on this Mac is signed in to right
/// now (read only: Limits never renews those, so it can never sign them out), or both at once.
struct AccountRef {
    var provider: Provider
    var accountId: String
    var email: String?
    var isCurrent = false
    var saved: SavedAccount?
    var cliClaude: ClaudeTokens?
    var cliCursor: CursorAuth?
    var cliCodexHome: String?

    var id: String { "\(provider.rawValue):\(accountId)" }
}

/// Where things live, and reading the sign-ins Claude Code and Codex keep on this Mac.
enum AccountStore {
    static let support = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Limits", isDirectory: true)
    static let file = support.appendingPathComponent("accounts.json")
    static let codexHomes = support.appendingPathComponent("codex", isDirectory: true)
    static let claudeService = "Claude Code-credentials"
    static let cliCodexHome = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex").path

    // MARK: Saved accounts (tokens included, so the file is private to this user)

    static func load() -> [SavedAccount] {
        guard let data = try? Data(contentsOf: file) else { return [] }
        return (try? JSONDecoder().decode([SavedAccount].self, from: data)) ?? []
    }

    static func save(_ accounts: [SavedAccount]) {
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(accounts) else { return }
        try? data.write(to: file, options: [.atomic])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    // MARK: This Mac's Claude Code and Codex

    /// The account Claude Code is signed in to, from its Keychain item. Read through
    /// /usr/bin/security, which Claude Code itself uses, so macOS doesn't ask each rebuild.
    static func cliClaude() -> (tokens: ClaudeTokens, accountId: String)? {
        let r = Shell.run("/usr/bin/security", ["find-generic-password", "-s", claudeService, "-w"])
        guard r.status == 0 else { return nil }
        return claudeTokens(fromSecret: r.out)
    }

    static func claudeTokens(fromSecret secret: String) -> (tokens: ClaudeTokens, accountId: String)? {
        var text = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.hasPrefix("{"), let decoded = hexDecoded(text) { text = decoded }   // older versions store hex
        guard let root = JSONObject.parse(Data(text.utf8)), let o = root["claudeAiOauth"] as? [String: Any],
              let access = o["accessToken"] as? String else { return nil }
        let tokens = ClaudeTokens(accessToken: access, refreshToken: o["refreshToken"] as? String,
                                  expiresAt: (o["expiresAt"] as? NSNumber)?.doubleValue ?? 0,
                                  subscriptionType: o["subscriptionType"] as? String,
                                  rateLimitTier: o["rateLimitTier"] as? String)
        return (tokens, (o["accountUuid"] as? String) ?? "unknown")
    }

    /// Codex's sign-in in `home`/auth.json: access token, account id, email.
    static func codexAuth(home: String) -> (access: String, accountId: String, email: String?, expires: Date?)? {
        guard let root = JSONObject.parse(try? Data(contentsOf: URL(fileURLWithPath: home).appendingPathComponent("auth.json"))),
              let t = root["tokens"] as? [String: Any], let access = t["access_token"] as? String,
              let account = t["account_id"] as? String else { return nil }
        let email = (t["id_token"] as? String).flatMap { JWT.claims($0)?["email"] as? String }
        let expires = (JWT.claims(access)?["exp"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
        return (access, account, email, expires)
    }

    /// Saved accounts plus whatever Claude Code and Codex are signed in to, merged by account.
    static func refs(saved: [SavedAccount]) -> [AccountRef] {
        var refs = saved.map { AccountRef(provider: $0.provider, accountId: $0.accountId, email: $0.email, saved: $0) }
        func merge(_ ref: AccountRef) {
            if let i = refs.firstIndex(where: { $0.id == ref.id }) {
                refs[i].isCurrent = true
                refs[i].cliClaude = ref.cliClaude
                refs[i].cliCodexHome = ref.cliCodexHome
                refs[i].email = refs[i].email ?? ref.email
            } else {
                refs.append(ref)
            }
        }
        if let cli = cliClaude() {
            merge(AccountRef(provider: .claude, accountId: cli.accountId, isCurrent: true, cliClaude: cli.tokens))
        }
        if let cli = codexAuth(home: cliCodexHome) {
            merge(AccountRef(provider: .codex, accountId: cli.accountId, email: cli.email, isCurrent: true, cliCodexHome: cliCodexHome))
        }
        if let cursor = CursorAuth.load() {
            merge(AccountRef(provider: .cursor, accountId: cursor.accountId, email: cursor.email,
                             isCurrent: true, cliCursor: cursor))
        }
        // Claude Code first, then Codex; within each, the one in use first, then by email.
        func key(_ r: AccountRef) -> (Int, Int, String) {
            (Provider.allCases.firstIndex(of: r.provider) ?? 0, r.isCurrent ? 0 : 1, r.email ?? "~")
        }
        return refs.sorted { key($0) < key($1) }
    }

    private static func hexDecoded(_ s: String) -> String? {
        guard s.count % 2 == 0, s.allSatisfy(\.isHexDigit) else { return nil }
        var bytes = [UInt8]()
        var i = s.startIndex
        while i < s.endIndex {
            let j = s.index(i, offsetBy: 2)
            guard let b = UInt8(s[i..<j], radix: 16) else { return nil }
            bytes.append(b)
            i = j
        }
        return String(bytes: bytes, encoding: .utf8)
    }
}

// MARK: Small helpers

enum JSONObject {
    static func parse(_ data: Data?) -> [String: Any]? {
        data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }
}

enum JWT {
    /// The claims of a JWT (not verified; only used to read our own tokens' email and expiry).
    static func claims(_ token: String) -> [String: Any]? {
        let parts = token.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var b64 = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        b64 += String(repeating: "=", count: (4 - b64.count % 4) % 4)
        return JSONObject.parse(Data(base64Encoded: b64))
    }
}

enum Shell {
    /// Runs a program and returns its exit status and standard output.
    @discardableResult
    static func run(_ path: String, _ args: [String], env: [String: String] = [:]) -> (status: Int32, out: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        if !env.isEmpty { p.environment = ProcessInfo.processInfo.environment.merging(env) { $1 } }
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return (-1, "") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}
