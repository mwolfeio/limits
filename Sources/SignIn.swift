import Foundation

/// "Add … Account…": runs the provider's own sign-in command in a fresh, private folder, so the
/// new sign-in belongs to Limits alone and the one Claude Code / Codex use is never touched.
enum SignIn {
    struct Failure: Error, CustomStringConvertible { let description: String }

    /// `claude auth login` with its own CLAUDE_CONFIG_DIR. Claude Code saves that sign-in in a new
    /// Keychain item; Limits copies it into its own store and deletes the item.
    static func addClaude() async throws -> SavedAccount {
        guard let claude = Binaries.claude() else { throw Failure(description: "Couldn't find Claude Code (the `claude` command).") }
        let dir = AccountStore.support.appendingPathComponent("sign-in-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let before = claudeKeychainItems()
        let status = await runInTerminal(claude, ["auth", "login", "--claudeai"], env: ["CLAUDE_CONFIG_DIR": dir.path])
        var found: (tokens: ClaudeTokens, accountId: String)?
        for service in claudeKeychainItems().subtracting(before) where service != AccountStore.claudeService {
            let r = Shell.run("/usr/bin/security", ["find-generic-password", "-s", service, "-w"])
            if found == nil, r.status == 0 { found = AccountStore.claudeTokens(fromSecret: r.out) }
            Shell.run("/usr/bin/security", ["delete-generic-password", "-s", service])
        }
        if found == nil, let file = try? String(contentsOf: dir.appendingPathComponent(".credentials.json"), encoding: .utf8) {
            found = AccountStore.claudeTokens(fromSecret: file)      // where Claude Code keeps it without a Keychain
        }
        guard var found else {
            throw Failure(description: status == 0 ? "Signed in, but couldn't find the sign-in Claude Code saved." : "The sign-in didn't finish.")
        }
        let profile = await ClaudeAPI.profile(token: found.tokens.accessToken)
        if found.accountId == "unknown", let uuid = profile.uuid { found.accountId = uuid }
        return SavedAccount(provider: .claude, accountId: found.accountId, email: profile.email, claude: found.tokens)
    }

    /// `codex login` with its own CODEX_HOME, kept under Limits' folder. Codex writes auth.json there.
    static func addCodex() async throws -> SavedAccount {
        guard let codex = Binaries.codex() else { throw Failure(description: "Couldn't find Codex (the `codex` command).") }
        let home = AccountStore.codexHomes.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        _ = await runInTerminal(codex, ["login", "-c", "cli_auth_credentials_store=\"file\""], env: ["CODEX_HOME": home.path])
        guard let auth = AccountStore.codexAuth(home: home.path) else {
            try? FileManager.default.removeItem(at: home)
            throw Failure(description: "The sign-in didn't finish.")
        }
        return SavedAccount(provider: .codex, accountId: auth.accountId, email: auth.email, codexHome: home.path)
    }

    /// Names of Claude Code's Keychain items (names only; nothing secret is read).
    private static func claudeKeychainItems() -> Set<String> {
        let out = Shell.run("/usr/bin/security", ["dump-keychain"]).out
        let pattern = try! NSRegularExpression(pattern: #""svce"<blob>="(Claude Code-credentials[^"]*)""#)
        let range = NSRange(out.startIndex..., in: out)
        return Set(pattern.matches(in: out, range: range).compactMap { Range($0.range(at: 1), in: out).map { String(out[$0]) } })
    }

    /// Runs a sign-in command in a pseudo-terminal (/usr/bin/script), as if typed in Terminal.
    /// If it asks to press Enter to open the browser, it gets an Enter. Gives up after `timeout`.
    static func runInTerminal(_ exe: String, _ args: [String], env: [String: String], timeout: TimeInterval = 300) async -> Int32 {
        await withCheckedContinuation { (done: CheckedContinuation<Int32, Never>) in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/script")
            p.arguments = ["-q", "/dev/null", exe] + args
            p.environment = ProcessInfo.processInfo.environment.merging(env.merging(["TERM": "xterm-256color"]) { $1 }) { $1 }
            let input = Pipe(), output = Pipe()
            p.standardInput = input
            p.standardOutput = output
            p.standardError = output
            let seen = Buffer()
            output.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                guard !data.isEmpty else { handle.readabilityHandler = nil; return }
                if seen.append(String(decoding: data, as: UTF8.self)) != nil {
                    try? input.fileHandleForWriting.write(contentsOf: Data("\r".utf8))
                }
            }
            p.terminationHandler = { proc in done.resume(returning: proc.terminationStatus) }
            do { try p.run() } catch { done.resume(returning: -1); return }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { if p.isRunning { p.terminate() } }
        }
    }

    /// Output seen since the last prompt was answered (lower-cased), shared with the read handler.
    private final class Buffer: @unchecked Sendable {
        private var text = ""
        private let lock = NSLock()
        /// Appends a chunk; returns the text so far if it holds a prompt, and starts over.
        func append(_ chunk: String) -> String? {
            lock.lock(); defer { lock.unlock() }
            text += chunk.lowercased()
            guard text.contains("press enter") || text.contains("press return") else { return nil }
            defer { text = "" }
            return text
        }
    }
}

/// Finding the `claude` and `codex` commands. Login items start with a bare PATH, so look in the
/// usual install places first, then ask a login shell.
enum Binaries {
    static func claude() -> String? {
        first(["~/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude", "~/.claude/local/claude", "~/.bun/bin/claude"])
            ?? fromShell("claude")
    }

    static func codex() -> String? {
        first(["/opt/homebrew/bin/codex", "/usr/local/bin/codex", "~/.local/bin/codex", "~/.bun/bin/codex",
               "/Applications/Codex.app/Contents/Resources/codex"])
            ?? newestT3Codex() ?? fromShell("codex")
    }

    private static func first(_ paths: [String]) -> String? {
        paths.map { NSString(string: $0).expandingTildeInPath }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// T3 Code keeps its own copy of Codex under ~/.t3/tools/codex/<version>/bin/codex.
    private static func newestT3Codex() -> String? {
        let root = NSString(string: "~/.t3/tools/codex").expandingTildeInPath
        let versions = (try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []
        return versions.sorted { $0.compare($1, options: .numeric) == .orderedDescending }
            .map { "\(root)/\($0)/bin/codex" }
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private static func fromShell(_ name: String) -> String? {
        let path = Shell.run("/bin/zsh", ["-lc", "whence -p \(name)"]).out.trimmingCharacters(in: .whitespacesAndNewlines)
        // cmux's wrappers only work inside cmux, so skip them.
        return !path.isEmpty && !path.contains(".cmuxterm") && FileManager.default.isExecutableFile(atPath: path) ? path : nil
    }
}
