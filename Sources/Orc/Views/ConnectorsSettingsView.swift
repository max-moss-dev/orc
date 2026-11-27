import SwiftUI

/// Settings → Connectors: connect outside accounts once and see which apps may use them.
struct ConnectorsSettingsView: View {
    @ObservedObject var store: AppStore
    @ObservedObject private var connectors = ConnectorService.shared
    @State private var tokenInput = ""
    @State private var organizationInput = ""
    @State private var instagramToken = ""
    @State private var instagramAccount = ""
    @State private var instagramBase = ""
    @State private var instagramBaseEdit: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            ForEach(ConnectorID.allCases) { connector in
                VStack(alignment: .leading, spacing: 8) {
                    OrcSectionTitle(connector.title).padding(.leading, 4)
                    VStack(alignment: .leading, spacing: 12) { card(connector) }.modifier(OrcCard())
                }
            }
        }
    }

    @ViewBuilder
    private func card(_ connector: ConnectorID) -> some View {
        if connector == .instagram { instagramCard } else { productiveCard(connector) }
    }

    @ViewBuilder
    private var instagramCard: some View {
        if let account = connectors.accounts[.instagram] {
            row("Account", account.username.map { "@" + $0 } ?? "Instagram")
            row("Account ID", account.organizationID)
            Divider().opacity(0.6)
            VStack(alignment: .leading, spacing: 6) {
                Text("Public media address").font(.system(size: 13))
                HStack(spacing: 10) {
                    TextField("https://name.trycloudflare.com", text: Binding(
                        get: { instagramBaseEdit ?? account.publicBaseURL ?? "" },
                        set: { instagramBaseEdit = $0 }
                    )).modifier(OrcInsetField())
                    Button("Save") {
                        connectors.setPublicBaseURL(instagramBaseEdit ?? "")
                        if connectors.error == nil { instagramBaseEdit = nil }
                    }
                    .buttonStyle(SecondaryButtonStyle())
                    .disabled(instagramBaseEdit == nil)
                }
                note(tunnelNote)
            }
            approvedList(.instagram, writeLabel: "publish posts")
            Divider().opacity(0.6)
            Button("Disconnect") { connectors.disconnect(.instagram) }.buttonStyle(SecondaryButtonStyle())
        } else {
            note("Connect an Instagram professional account so Planner can publish posts for you. Apps never see the token: Orc adds it to each request, and each app asks you once.")
            SecureField("Long-lived access token", text: $instagramToken).modifier(OrcInsetField())
            TextField("Instagram account ID (numbers)", text: $instagramAccount).modifier(OrcInsetField())
            HStack(spacing: 10) {
                TextField("Public media address, https (optional)", text: $instagramBase).modifier(OrcInsetField())
                Button("Connect") {
                    Task {
                        await connectors.connectInstagram(token: instagramToken, accountID: instagramAccount, publicBaseURL: instagramBase)
                        if connectors.accounts[.instagram] != nil { instagramToken = ""; instagramAccount = ""; instagramBase = "" }
                    }
                }
                .buttonStyle(PrimaryButtonStyle(compact: true))
                .disabled(instagramToken.isEmpty || instagramAccount.isEmpty || connectors.busy)
            }
            Link("Create a Meta app and token (Instagram Graph API, Content Publishing)",
                 destination: URL(string: "https://developers.facebook.com/docs/instagram-platform/content-publishing")!)
                .font(.system(size: 12)).foregroundStyle(.secondary)
            note("The token needs instagram_basic and instagram_content_publish. " + tunnelNote)
        }
        if let error = connectors.error { Text(error).font(.system(size: 12)).foregroundStyle(WorkspaceChrome.destructiveColor) }
    }

    private var tunnelNote: String {
        "Instagram fetches photos and videos only from public https links. Run a tunnel to http://127.0.0.1:\(MediaShareServer.port) (for example cloudflared tunnel --url http://127.0.0.1:\(MediaShareServer.port)) and enter its address. Orc then shares only the files of the post being published, for at most 30 minutes, under a random link, and closes it after publishing."
    }

    @ViewBuilder
    private func approvedList(_ connector: ConnectorID, writeLabel: String) -> some View {
        let approved = connectors.approvedApps(connector, apps: store.runtimeWebApps)
        if approved.isEmpty {
            note("No app uses \(connector.title) yet. An app asks once the first time it needs the account.")
        } else {
            Divider().opacity(0.6)
            ForEach(approved, id: \.app.id) { item in
                HStack {
                    Text(item.app.name).font(.system(size: 13))
                    Text(item.access == .write ? writeLabel : "read only")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                    Spacer()
                    Button("Revoke") { connectors.revoke(connector, app: item.app) }.buttonStyle(SecondaryButtonStyle())
                }
            }
        }
    }

    @ViewBuilder
    private func productiveCard(_ connector: ConnectorID) -> some View {
        if let account = connectors.accounts[connector] {
            row("Account", [account.personName, account.organizationName].compactMap { $0 }.joined(separator: " · "))
            row("Organization ID", account.organizationID)
            approvedList(connector, writeLabel: "read, time and status")
            Divider().opacity(0.6)
            Button("Disconnect") { connectors.disconnect(connector) }.buttonStyle(SecondaryButtonStyle())
        } else {
            note("Connect \(connector.title) so apps can read your tasks and track time. Apps never see the token: Orc adds it to each request, and each app asks you once.")
            SecureField("API token", text: $tokenInput).modifier(OrcInsetField())
            HStack(spacing: 10) {
                TextField("Organization ID", text: $organizationInput).modifier(OrcInsetField())
                Button("Connect") {
                    Task {
                        await connectors.connect(connector, token: tokenInput, organizationID: organizationInput)
                        if connectors.accounts[connector] != nil { tokenInput = ""; organizationInput = "" }
                    }
                }
                .buttonStyle(PrimaryButtonStyle(compact: true))
                .disabled(tokenInput.isEmpty || organizationInput.isEmpty || connectors.busy)
            }
            Link("Create a token in Productive (Settings → API integrations)", destination: URL(string: "https://app.productive.io/")!)
                .font(.system(size: 12)).foregroundStyle(.secondary)
            note("The token page also shows the organization ID. Orc keeps the token in a file only you can read.")
        }
        if let error = connectors.error { Text(error).font(.system(size: 12)).foregroundStyle(WorkspaceChrome.destructiveColor) }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(value).multilineTextAlignment(.trailing).textSelection(.enabled)
        }
        .font(.system(size: 13))
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}
