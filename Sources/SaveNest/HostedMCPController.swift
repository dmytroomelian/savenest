import AppKit
import Foundation
import SwiftUI
import SaveNestCore

struct HostedMCPConnection: Decodable, Identifiable {
    let id: String
    let name: String
    let scope: String
    let expiresAt: String
    let revokedAt: String?
    enum CodingKeys: String, CodingKey {
        case id, name, scope
        case expiresAt = "expires_at", revokedAt = "revoked_at"
    }
    var active: Bool { revokedAt == nil && (Self.date(expiresAt).map { $0 > Date() } ?? false) }
    static func date(_ value: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: value) ?? ISO8601DateFormatter().date(from: value)
    }
}
struct HostedMCPStatus: Decodable {
    let enabled: Bool
    let keys: [HostedMCPConnection]
    let endpoint: URL
}
struct HostedMCPNewKey: Decodable {
    let id: String
    let scope: String
    let expiresAt: String
    let key: String
    enum CodingKeys: String, CodingKey { case id, scope, key; case expiresAt = "expires_at" }
}

@MainActor
protocol HostedMCPAccount: AnyObject {
    var hostedSessionID: UUID { get }
    var hostedUserID: String? { get }
    func loadHostedConnections() async throws -> HostedMCPStatus
    func createHostedConnection(name: String) async throws -> HostedMCPNewKey
    func revokeHostedConnection(id: String?) async throws
}

extension AccountController: HostedMCPAccount {
    var hostedSessionID: UUID { cloudSessionID }
    var hostedUserID: String? { account?.user.id }
    func loadHostedConnections() async throws -> HostedMCPStatus {
        try await cloudRequest("api/mcp/connections")
    }
    func createHostedConnection(name: String) async throws -> HostedMCPNewKey {
        struct Body: Encodable { let action = "create"; let name: String; let consent = true }
        return try await cloudRequest("api/mcp/connections", method: "POST", body: JSONEncoder().encode(Body(name: name)))
    }
    func revokeHostedConnection(id: String?) async throws {
        struct Body: Encodable { let action: String; let id: String? }
        struct Result: Decodable { let ok: Bool }
        let result: Result = try await cloudRequest("api/mcp/connections", method: "POST",
            body: JSONEncoder().encode(Body(action: id == nil ? "disable" : "revoke", id: id)))
        guard result.ok else { throw AccountFailure.invalidResponse }
    }
}

@MainActor
final class HostedMCPController: ObservableObject {
    @Published private(set) var status: HostedMCPStatus?
    @Published private(set) var newKey: HostedMCPNewKey?
    @Published private(set) var busy = false
    @Published private(set) var message: String?
    private let account: any HostedMCPAccount
    private var operation = UUID()
    private var observedSession: UUID?

    init(account: any HostedMCPAccount) { self.account = account }

    func reset() {
        operation = UUID(); observedSession = account.hostedSessionID
        status = nil; newKey = nil; message = nil; busy = false
        HostedMCPClipboard.clearIfOwned()
    }
    func hideKey() { newKey = nil; HostedMCPClipboard.clearIfOwned() }
    func leave() { operation = UUID(); busy = false; hideKey() }
    private func begin() -> (UUID, UUID, String)? {
        if observedSession != account.hostedSessionID { reset() }
        guard !busy, let user = account.hostedUserID else { return nil }
        busy = true; message = nil; operation = UUID()
        return (operation, account.hostedSessionID, user)
    }
    private func current(_ request: (UUID, UUID, String)) -> Bool {
        operation == request.0 && account.hostedSessionID == request.1 && account.hostedUserID == request.2 && !Task.isCancelled
    }
    private func finish(_ request: (UUID, UUID, String)) { if operation == request.0 { busy = false } }
    static func validEndpoint(_ url: URL) -> Bool {
        url.scheme == "https" && url.user == nil && url.password == nil && url.query == nil && url.fragment == nil && url.port == nil
            && ["https://d7ltannvnl.execute-api.eu-north-1.amazonaws.com/api/mcp", "https://mcp.savenest.app/", "https://savenest.app/api/mcp"].contains(url.absoluteString)
    }
    private func checked(_ value: HostedMCPStatus) throws -> HostedMCPStatus {
        guard Self.validEndpoint(value.endpoint), value.keys.count <= 10,
              value.keys.allSatisfy({ UUID(uuidString: $0.id) != nil && $0.scope == "library.read" }) else { throw AccountFailure.invalidResponse }
        return value
    }
    func refresh() async {
        guard let request = begin() else { return }
        defer { finish(request) }
        do {
            let value = try checked(await account.loadHostedConnections())
            guard current(request) else { return }
            status = value
        } catch { if current(request) { message = error.localizedDescription } }
    }
    func create(name: String, consent: Bool) async {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard consent else { message = "Allow cloud AI access before creating a connection."; return }
        guard !name.isEmpty, name.count <= 80 else { message = "Enter a connection name, up to 80 characters."; return }
        guard let request = begin() else { return }
        defer { finish(request) }
        hideKey()
        do {
            let result = try await account.createHostedConnection(name: name)
            guard current(request) else { return }
            guard UUID(uuidString: result.id) != nil, result.scope == "library.read", result.key.utf8.count == 47,
                  result.key.range(of: "^snm_[A-Za-z0-9_-]{43}$", options: .regularExpression) != nil else { throw AccountFailure.invalidResponse }
            newKey = result
            message = "Connection created. Copy its key now; it cannot be shown again."
            do {
                let value = try checked(await account.loadHostedConnections())
                if current(request) { status = value }
            } catch {
                if current(request) { message = "Connection created. Copy its key now, then refresh the connection list." }
            }
        } catch { if current(request) { message = error.localizedDescription } }
    }
    func revoke(id: String? = nil) async {
        guard let request = begin() else { return }
        defer { finish(request) }
        do {
            try await account.revokeHostedConnection(id: id)
            guard current(request) else { return }
            if id == nil || id == newKey?.id { hideKey() }
            // Do not display a stale enabled state if the following refresh fails.
            status = nil
            message = id == nil ? "Cloud AI access disabled. All remote keys revoked." : "Remote connection revoked."
            do {
                let value = try checked(await account.loadHostedConnections())
                if current(request) { status = value }
            } catch {
                if current(request) { message = "Access revoked. Refresh to reload the connection list." }
            }
        } catch { if current(request) { message = error.localizedDescription } }
    }
}

/// The one-time key never enters preferences, Keychain, logs, or the renderer.
/// Clear only our clipboard item, never content the user copied afterward.
@MainActor
enum HostedMCPClipboard {
    private static var ownedChange: Int?
    static func copy(_ key: String) {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(key, forType: .string)
        board.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        board.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        let change = board.changeCount; ownedChange = change
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) {
            guard ownedChange == change else { return }
            clearIfOwned()
        }
    }
    static func clearIfOwned() {
        if let change = ownedChange, NSPasteboard.general.changeCount == change { NSPasteboard.general.clearContents() }
        ownedChange = nil
    }
}
