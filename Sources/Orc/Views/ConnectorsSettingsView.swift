import SwiftUI

/// Settings → Connectors: connect outside accounts once and see which apps may use them.
struct ConnectorsSettingsView: View {
    @ObservedObject var store: AppStore
    @ObservedObject private var connectors = ConnectorService.shared
    @State private var tokenInput = ""
    @State private var organizationInput = ""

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
        if let account = connectors.accounts[connector] {
            row("Account", [account.personName, account.organizationName].compactMap { $0 }.joined(separator: " · "))
            row("Organization ID", account.organizationID)
            let approved = connectors.approvedApps(connector, apps: store.runtimeWebApps)
            if approved.isEmpty {
                note("No app uses \(connector.title) yet. An app asks once the first time it needs the account.")
            } else {
                Divider().opacity(0.6)
                ForEach(approved, id: \.app.id) { item in
                    HStack {
                        Text(item.app.name).font(.system(size: 13))
                        Text(item.access == .write ? "read, time and status" : "read only")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                        Spacer()
                        Button("Revoke") { connectors.revoke(connector, app: item.app) }.buttonStyle(SecondaryButtonStyle())
                    }
                }
            }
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
