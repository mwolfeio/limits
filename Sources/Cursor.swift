import Foundation
import CommonCrypto

/// Reads Cursor's own session without changing or renewing it. Never persists the token in Limits.
struct CursorAuth {
    var token: String
    var accountId: String
    var email: String?

    static func load() -> CursorAuth? {
        let path = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Cursor/User/globalStorage/state.vscdb").path
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        let result = Shell.run("/usr/bin/sqlite3", ["-readonly", "-json", path,
            "SELECT key, value FROM ItemTable WHERE key IN ('cursorAuth/accessToken', 'cursorAuth/cachedEmail');"])
        guard result.status == 0,
              let rows = try? JSONSerialization.jsonObject(with: Data(result.out.utf8)) as? [[String: String]] else { return nil }
        let values = Dictionary(rows.compactMap { row -> (String, String)? in
            guard let key = row["key"], let value = row["value"] else { return nil }
            return (key, value)
        }, uniquingKeysWith: { _, new in new })
        guard var token = values["cursorAuth/accessToken"], !token.isEmpty else { return nil }
        if token.hasPrefix("cursor-safe-storage:") { token = decrypt(token) ?? "" }
        let email = values["cursorAuth/cachedEmail"]
        let account = (JWT.claims(token)?["sub"] as? String)?.split(separator: "|").last.map(String.init)
        return CursorAuth(token: token, accountId: account ?? email ?? "local", email: email)
    }

    func headers(now: Date = Date()) throws -> [String: String] {
        guard let claims = JWT.claims(token), let expiry = claims["exp"] as? NSNumber,
              expiry.doubleValue > now.timeIntervalSince1970 + 60,
              let subject = claims["sub"] as? String, let user = subject.split(separator: "|").last,
              !user.isEmpty, user.unicodeScalars.allSatisfy(CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-").contains),
              token.split(separator: ".").count == 3,
              token.unicodeScalars.allSatisfy(CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-").contains)
        else { throw UsageError.signedOut("Open Cursor to renew its sign-in.") }
        return ["Cookie": "WorkosCursorSessionToken=\(user)%3A%3A\(token)", "Origin": "https://cursor.com"]
    }

    /// Electron's macOS safeStorage format (Cursor 3.27+): v10 + AES-CBC ciphertext.
    private static func decrypt(_ token: String) -> String? {
        let prefix = "cursor-safe-storage:v1:"
        guard token.hasPrefix(prefix), let encrypted = Data(base64Encoded: String(token.dropFirst(prefix.count))),
              encrypted.starts(with: Data("v10".utf8)), encrypted.count > 3, (encrypted.count - 3) % 16 == 0 else { return nil }
        for account in ["Cursor Key", "Cursor"] {
            let result = Shell.run("/usr/bin/security", ["find-generic-password", "-s", "Cursor Safe Storage", "-a", account, "-w"])
            guard result.status == 0 else { continue }
            let password = Array(result.out.trimmingCharacters(in: .newlines).utf8)
            let salt = Array("saltysalt".utf8)
            var key = [UInt8](repeating: 0, count: 16)
            let derived = password.withUnsafeBytes { p in salt.withUnsafeBytes { s in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), p.baseAddress!.assumingMemoryBound(to: Int8.self), password.count,
                    s.baseAddress!.assumingMemoryBound(to: UInt8.self), salt.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1), 1003, &key, key.count)
            } }
            guard derived == kCCSuccess else { continue }
            let ciphertext = Array(encrypted.dropFirst(3)), iv = [UInt8](repeating: 32, count: 16)
            var output = [UInt8](repeating: 0, count: ciphertext.count + 16), count = 0
            let status = CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                key, key.count, iv, ciphertext, ciphertext.count, &output, output.count, &count)
            if status == kCCSuccess, let decoded = String(bytes: output.prefix(count), encoding: .utf8), JWT.claims(decoded) != nil { return decoded }
        }
        return nil
    }
}

/// Cursor and Grok Bot share the Cursor session. These are private dashboard endpoints.
enum CursorAPI {
    static func usage(_ auth: CursorAuth) async throws -> UsageSnapshot {
        let headers = try auth.headers()
        do {
            let summary = try await HTTP.getJSON(URL(string: "https://cursor.com/api/usage-summary")!, headers: headers)
            let grok: [String: Any]?
            do {
                grok = try await HTTP.postJSON(URL(string: "https://cursor.com/api/dashboard/get-sand-usage-status")!,
                    body: Data("{}".utf8), contentType: "application/json", headers: headers)
            } catch { grok = nil }
            return try parse(summary: summary, grok: grok, email: auth.email)
        } catch UsageError.http(let code) where code == 401 || code == 403 {
            throw UsageError.signedOut("Open Cursor to renew its sign-in.")
        }
    }

    static func parse(summary: [String: Any], grok: [String: Any]?, email: String?, now: Date = Date()) throws -> UsageSnapshot {
        let individual = summary["individualUsage"] as? [String: Any]
        let plan = individual?["plan"] as? [String: Any]
        let end = (summary["billingCycleEnd"] as? String).flatMap(HTTP.date)
        let start = (summary["billingCycleStart"] as? String).flatMap(HTTP.date)
        let length = max(0, end.flatMap { end in start.map { end.timeIntervalSince($0) } } ?? 0)
        func percent(_ value: Any?) -> Double? {
            guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite, n.doubleValue >= 0 else { return nil }
            return n.doubleValue
        }
        var windows: [LimitWindow] = []
        var grokWindow: LimitWindow?
        if let grok {
            let paid = (grok["includedLimitZero"] as? Bool).map { !$0 } ?? (grok["hasNonZeroIncludedLimit"] as? Bool) ?? false
            let trial = (grok["sandTrialExpiresAt"] as? String).flatMap(HTTP.date).map { $0 > now } ?? false
            if (paid || trial), let used = percent(grok["usagePercent"]) {
                let reset = paid ? (grok["nextResetTimestampUtc"] as? String).flatMap(HTTP.date) : nil
                grokWindow = LimitWindow(name: "Grok Bot", usedPercent: used, resetsAt: reset, length: paid ? 7 * 86_400 : 0)
            }
        }
        // Unified plans share one weekly pool. Do not show stale monthly quotas alongside it.
        if grok?["isUnified"] as? Bool == true, let pool = grokWindow, let reset = pool.resetsAt, reset > now {
            windows = [LimitWindow(name: "Weekly", usedPercent: pool.usedPercent, resetsAt: reset, length: pool.length)]
        } else {
            if plan?["enabled"] as? Bool != false {
                for (key, label) in [("totalPercentUsed", "Total"), ("autoPercentUsed", "Auto"), ("apiPercentUsed", "API")] {
                    if let used = percent(plan?[key]) { windows.append(LimitWindow(name: label, usedPercent: used, resetsAt: end, length: length)) }
                }
            }
            if let grokWindow { windows.append(grokWindow) }
        }
        guard !windows.isEmpty else { throw UsageError.badResponse }
        return UsageSnapshot(email: email, plan: Format.plan(summary["membershipType"] as? String), windows: windows,
                             note: grok == nil ? "Grok Bot usage unavailable" : nil)
    }
}
