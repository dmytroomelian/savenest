import AppKit
import SwiftUI

struct HostedMCPSettingsView: View {
    @ObservedObject var account: AccountController
    @StateObject private var hosted: HostedMCPController
    let showAccount: () -> Void
    @State private var name = ""
    @State private var consent = false
    @State private var confirmingDisable = false
    @State private var copied = false

    init(account: AccountController, showAccount: @escaping () -> Void) {
        self.account = account; self.showAccount = showAccount
        _hosted = StateObject(wrappedValue: HostedMCPController(account: account))
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Remote agents", systemImage: "network").font(.system(size: 15, weight: .semibold))
                Spacer()
                if hosted.busy { ProgressView().controlSize(.small) }
                Button("Refresh") { Task { await hosted.refresh() } }.buttonStyle(QuietButton())
                    .disabled(hosted.busy || account.account == nil)
            }
            Text("Give Hermes or another remote agent read-only access to your latest synced library, even when this Mac is offline.")
                .font(.system(size: 12)).foregroundStyle(Color.muted)
            if account.account == nil {
                Text("Sign in to Savenest to manage remote connections.").font(.system(size: 12))
                Button("Account & Pro…", action: showAccount).buttonStyle(QuietButton())
            } else {
                if let status = hosted.status {
                    Label(status.enabled ? "Cloud AI access is on" : "Cloud AI access is off", systemImage: status.enabled ? "checkmark.circle" : "pause.circle")
                        .font(.system(size: 12, weight: .medium))
                    endpoint(status.endpoint)
                    ForEach(status.keys) { key in connection(key) }
                }
                if !account.hasVerifiedSubscription {
                    Text("Creating a connection requires active Pro. You can still revoke existing keys.").font(.system(size: 12)).foregroundStyle(Color.muted)
                    Button("Account & Pro…", action: showAccount).buttonStyle(QuietButton())
                }
                VStack(alignment: .leading, spacing: 10) {
                    TextField("Connection name, e.g. Hermes", text: $name).textFieldStyle(.roundedBorder)
                        .accessibilityLabel("Remote connection name")
                    Toggle("Allow cloud AI access to my saved library", isOn: $consent)
                        .font(.system(size: 12))
                    Text("The agent can read saved links and quick notes. Returned content may reach its AI provider. Tabs, browser history, article bodies and Obsidian files are excluded.")
                        .font(.system(size: 11)).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
                    Button("Create read-only key") {
                        Task {
                            await hosted.create(name: name, consent: consent)
                            if hosted.newKey != nil { name = ""; consent = false; copied = false }
                        }
                    }.buttonStyle(SageButton())
                        .disabled(hosted.busy || !consent || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || name.count > 80 || !account.hasVerifiedSubscription)
                }.disabled(hosted.busy)
                if let key = hosted.newKey {
                    VStack(alignment: .leading, spacing: 9) {
                        Text("Your new key").font(.system(size: 13, weight: .semibold))
                        Text("Copy it into your agent’s secret settings now. It cannot be retrieved later and expires after 90 days.")
                            .font(.system(size: 11)).foregroundStyle(Color.muted)
                        HStack {
                            Button(copied ? "Copied" : "Copy key") { HostedMCPClipboard.copy(key.key); copied = true }.buttonStyle(SageButton())
                            Button("Done") { hosted.hideKey(); copied = false }.buttonStyle(QuietButton())
                        }
                        Text("The clipboard clears after one minute. Use the key as an Authorization bearer header.")
                            .font(.system(size: 11)).foregroundStyle(Color.muted)
                    }.padding(14).background(Color.sage.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                }
                if hosted.status?.enabled == true {
                    Button("Disable cloud AI access…") { confirmingDisable = true }.buttonStyle(QuietButton()).disabled(hosted.busy)
                }
            }
            if let message = hosted.message { Text(message).font(.system(size: 11)).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true) }
            Text("Remote connections support saved-library reads only. OAuth-only clients and browser actions are not supported. Revocation cannot recall data already returned.")
                .font(.system(size: 11)).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
        }.padding(20).nestSurface()
        .task(id: account.cloudSessionID) {
            hosted.reset(); name = ""; consent = false; copied = false
            if account.account != nil { await hosted.refresh() }
        }
        .onChange(of: account.account?.user.id) { _, _ in
            hosted.reset(); name = ""; consent = false; copied = false
            Task { await hosted.refresh() }
        }
        .onDisappear { hosted.leave(); consent = false }
        .alert("Disable cloud AI access?", isPresented: $confirmingDisable) {
            Button("Disable and revoke keys", role: .destructive) { Task { await hosted.revoke() } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("All remote keys will stop working. Connections to AI apps on this Mac are unchanged.") }
    }
    private func endpoint(_ url: URL) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("MCP endpoint").font(.system(size: 12, weight: .medium))
                Spacer()
                Button("Copy URL") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(url.absoluteString, forType: .string) }.buttonStyle(QuietButton())
            }
            Text(url.absoluteString).font(.system(size: 11, design: .monospaced)).foregroundStyle(Color.muted).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
    private func connection(_ key: HostedMCPConnection) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(key.name).font(.system(size: 12, weight: .medium))
                Text(key.revokedAt != nil ? "Revoked" : key.active ? "Read-only · expires \(HostedMCPConnection.date(key.expiresAt)?.formatted(date: .abbreviated, time: .omitted) ?? key.expiresAt)" : "Expired")
                    .font(.system(size: 11)).foregroundStyle(Color.muted)
            }
            Spacer()
            if key.active {
                Button("Revoke") { Task { await hosted.revoke(id: key.id) } }.buttonStyle(QuietButton()).disabled(hosted.busy)
                    .accessibilityLabel("Revoke remote connection \(key.name)")
            }
        }.padding(.vertical, 6)
    }
}
