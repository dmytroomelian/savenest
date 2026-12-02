#if DEBUG
import Foundation

/// No account credentials, network requests, or clipboard writes.
@MainActor
enum HostedMCPSelfChecks {
    private struct Failed: LocalizedError { let errorDescription: String? }
    private static func expect(_ value: @autoclosure () -> Bool, _ message: String) throws {
        guard value() else { throw Failed(errorDescription: "Remote MCP check failed: " + message) }
    }
    private final class Account: HostedMCPAccount {
        var hostedSessionID = UUID()
        var hostedUserID: String? = "fixture"
        var loads = 0, creates = 0, revokes = 0
        var failLoad = false, failRevoke = false
        var holdCreate = false
        var pending: CheckedContinuation<HostedMCPNewKey, Error>?
        var status = HostedMCPStatus(enabled: false, keys: [], endpoint: URL(string: "https://savenest.app/api/mcp")!)
        var key = HostedMCPNewKey(id: UUID().uuidString, scope: "library.read", expiresAt: "2099-12-01T10:00:00.000Z", key: "snm_" + String(repeating: "a", count: 43))
        func loadHostedConnections() async throws -> HostedMCPStatus {
            loads += 1
            if failLoad { throw Failed(errorDescription: "Fixture unavailable") }
            return status
        }
        func createHostedConnection(name: String) async throws -> HostedMCPNewKey {
            creates += 1
            if holdCreate { return try await withCheckedThrowingContinuation { pending = $0 } }
            return key
        }
        func revokeHostedConnection(id: String?) async throws {
            revokes += 1
            if failRevoke { throw Failed(errorDescription: "Fixture revoke failed") }
        }
    }
    static func run() async throws {
        let account = Account()
        // Signed-out reads never call the account transport.
        let subject = HostedMCPController(account: account)
        account.hostedUserID = nil
        await subject.refresh()
        try expect(account.loads == 0, "signed-out transport denied")
        account.hostedUserID = "fixture"
        await subject.create(name: "Hermes", consent: false)
        await subject.create(name: "   ", consent: true)
        try expect(account.creates == 0, "consent and name required before transport")
        await subject.refresh()
        try expect(subject.status?.enabled == false, "default disabled state retained")
        account.failLoad = true
        await subject.create(name: "Hermes", consent: true)
        try expect(subject.newKey?.key == account.key.key && subject.message?.contains("created") == true, "one-time key survives follow-up refresh failure")
        account.failRevoke = true
        await subject.revoke()
        try expect(subject.newKey != nil, "failed revocation does not claim key revoked")
        account.failRevoke = false
        await subject.revoke()
        try expect(subject.newKey == nil && subject.status == nil && subject.message?.contains("revoked") == true, "successful disable clears key and stale status despite refresh failure")
        account.failLoad = false
        account.status = HostedMCPStatus(enabled: true, keys: [], endpoint: URL(string: "https://untrusted.example/api/mcp")!)
        await subject.refresh()
        try expect(subject.status == nil, "untrusted endpoint rejected")
        account.key = HostedMCPNewKey(id: UUID().uuidString, scope: "library.read", expiresAt: "2099-12-01T10:00:00Z", key: account.key.key + "\n")
        await subject.create(name: "Hermes", consent: true)
        try expect(subject.newKey == nil, "malformed secret not exposed")
        account.key = HostedMCPNewKey(id: UUID().uuidString, scope: "library.read", expiresAt: "2099-12-01T10:00:00Z", key: "snm_" + String(repeating: "b", count: 43))
        account.holdCreate = true
        let task = Task { await subject.create(name: "Hermes", consent: true) }
        for _ in 0..<1_000 {
            if account.pending != nil { break }
            await Task.yield()
        }
        guard let pending = account.pending else { throw Failed(errorDescription: "Fixture did not suspend") }
        account.hostedSessionID = UUID(); account.hostedUserID = "different-fixture"
        subject.reset()
        pending.resume(returning: account.key)
        await task.value
        try expect(subject.newKey == nil && subject.status == nil && !subject.busy, "account switch discards an in-flight secret")
        account.pending = nil
        let leaving = Task { await subject.create(name: "Hermes", consent: true) }
        for _ in 0..<1_000 {
            if account.pending != nil { break }
            await Task.yield()
        }
        guard let final = account.pending else { throw Failed(errorDescription: "Fixture did not suspend on leave") }
        subject.leave()
        final.resume(returning: account.key)
        await leaving.value
        try expect(subject.newKey == nil && !subject.busy, "leaving settings discards an in-flight secret")
        let data = Data(#"{"enabled":true,"endpoint":"https://savenest.app/api/mcp","keys":[{"id":"11111111-1111-4111-8111-111111111111","name":"Hermes","scope":"library.read","expires_at":"2099-12-01T10:00:00.000Z","revoked_at":null}]}"#.utf8)
        let decoded = try JSONDecoder().decode(HostedMCPStatus.self, from: data)
        try expect(decoded.keys.first?.active == true, "server snake-case dates decode")
        print("Remote MCP settings checks passed (consent, response validation, revocation, session races).")
    }
}
#endif
