import Foundation

@main struct CursorTests {
    static func main() throws {
        let now = HTTP.date("2026-12-02T12:00:00Z")!
        let summary: [String: Any] = [
            "billingCycleStart": "2026-11-30T20:51:16.000Z", "billingCycleEnd": "2026-12-30T20:51:16.000Z",
            "membershipType": "pro", "individualUsage": ["plan": ["enabled": true, "used": 2000, "limit": 2000,
                "totalPercentUsed": 21.025, "autoPercentUsed": 18.595, "apiPercentUsed": 100]]]
        let paid: [String: Any] = ["usagePercent": 0, "hasNonZeroIncludedLimit": true]
        let snap = try CursorAPI.parse(summary: summary, grok: paid, email: nil, now: now)
        assert(snap.windows.map(\.name) == ["Total", "Auto", "API", "Grok Bot"])
        assert(snap.weekly?.usedPercent == 21.025) // Never derive total from the exhausted API subquota.
        assert(snap.windows.last?.usedPercent == 0 && snap.windows.last?.resetsAt == nil)
        let missing = try CursorAPI.parse(summary: summary, grok: nil, email: nil, now: now)
        assert(missing.windows.count == 3 && missing.note != nil)
        var unified = paid
        unified["isUnified"] = true
        unified["usagePercent"] = 44
        unified["nextResetTimestampUtc"] = "2026-12-05T00:00:00Z"
        let shared = try CursorAPI.parse(summary: summary, grok: unified, email: nil, now: now)
        assert(shared.windows.count == 1 && shared.weekly?.name == "Weekly" && shared.weekly?.usedPercent == 44)
        unified["includedLimitZero"] = true // New field overrides old flag.
        let noAllowance = try CursorAPI.parse(summary: summary, grok: unified, email: nil, now: now)
        assert(noAllowance.windows.count == 3)
        unified["sandTrialExpiresAt"] = "2026-12-04T00:00:00Z"
        unified["usagePercent"] = 100
        let trial = try CursorAPI.parse(summary: summary, grok: unified, email: nil, now: now)
        assert(trial.windows.last?.usedPercent == 100 && trial.windows.last?.resetsAt == nil && trial.windows.last?.length == 0)
        unified["sandTrialExpiresAt"] = "2026-12-01T00:00:00Z"
        let expiredTrial = try CursorAPI.parse(summary: summary, grok: unified, email: nil, now: now)
        assert(expiredTrial.windows.count == 3)
        do {
            _ = try CursorAPI.parse(summary: [:], grok: ["usagePercent": true, "hasNonZeroIncludedLimit": true], email: nil)
            fatalError("Malformed usage must not become zero")
        } catch UsageError.badResponse { }
        do { _ = try CursorAuth(token: "invalid", accountId: "local").headers(); fatalError("Invalid token accepted") }
        catch UsageError.signedOut { }
        let encoded = try JSONSerialization.data(withJSONObject: ["sub": "google|user_test", "exp": now.timeIntervalSince1970 + 3600]).base64EncodedString()
            .replacingOccurrences(of: "=", with: "").replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
        let auth = CursorAuth(token: "eyJ.test.signature".replacingOccurrences(of: "test", with: encoded), accountId: "user_test")
        let headers = try auth.headers(now: now)
        assert(headers["Cookie"]?.hasPrefix("WorkosCursorSessionToken=user_test%3A%3A") == true)
        do { _ = try auth.headers(now: now.addingTimeInterval(3600)); fatalError("Expired token accepted") }
        catch UsageError.signedOut { }
        print("Cursor parsing and authentication checks passed")
    }
}
