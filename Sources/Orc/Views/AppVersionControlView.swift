import SwiftUI

/// The selected app's versions, pending changes and GitHub repository, as a sidebar next to the app.
struct AppVersionControlView: View {
    let app: MiniAppDefinition
    var onClose: () -> Void = {}
    /// Opens the file's changes in their own tab.
    var onOpenDiff: (AppFileChange) -> Void = { _ in }
    @ObservedObject private var control = AppVersionControl.shared
    @ObservedObject private var github = GitHubAccountService.shared
    @ObservedObject private var web = WebPublishService.shared
    @Environment(\.colorScheme) private var scheme
    @State private var message = ""
    @State private var remoteURL = ""
    @State private var isPrivate = true
    @State private var confirmRestore: String?
    @State private var hoveredVersion: String?
    @State private var hoveredChange: String?
    @State private var showAllChanges = false
    @State private var confirmDelete: String?
    /// Edit mode shows rename and delete on every version.
    @AppStorage("appVersionsAdvanced") private var editing = false
    @State private var renaming: String?
    @State private var renameText = ""

    private var state: AppRepoState { control.state(for: app) }
    private var canvas: Color { scheme == .dark ? Color(white: 0.095) : Color(white: 0.99) }
    /// Text fields sit inside the cards, a step darker than the card itself.
    private var inset: Color { scheme == .dark ? Color.black.opacity(0.28) : Color.black.opacity(0.05) }

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if state.error != nil || state.notice != nil {
                        VStack(alignment: .leading, spacing: 6) {
                            if let error = state.error {
                                Text(error).font(.system(size: 12)).foregroundStyle(WorkspaceChrome.destructiveColor).textSelection(.enabled)
                            }
                            if let notice = state.notice {
                                Text(notice).font(.system(size: 12)).foregroundStyle(.secondary).textSelection(.enabled)
                            }
                        }
                    }
                    changes.modifier(OrcCard())
                    remote.modifier(OrcCard())
                    if state.remoteURL != nil { webSite.modifier(OrcCard()) }
                    history.modifier(OrcCard())
                }
                .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(canvas)
        .task { await control.refresh(app) }
    }

    private var header: some View {
        HStack(spacing: 10) {
            GitHubMark().fill(Color.secondary).frame(width: 15, height: 15)
            Text(app.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
            Text(state.versionLabel).font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(.secondary).padding(.horizontal, 7).padding(.vertical, 2)
                .background(Color.primary.opacity(0.08), in: Capsule())
            Spacer(minLength: 0)
            if state.busy {
                if state.writingMessage { Text("Writing message…").font(.system(size: 11)).foregroundStyle(.secondary) }
                OrcLoader(size: 14)
            }
            Button(action: onClose) { Image(systemName: "xmark") }.help("Close")
        }
        .buttonStyle(ChromeButtonStyle()).foregroundStyle(.secondary)
        .padding(.horizontal, 20).frame(height: 48)
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
    }

    @ViewBuilder private var changes: some View {
        VStack(alignment: .leading, spacing: 12) {
            if state.hasChanges {
                sectionTitle("Unsaved changes · \(state.changes.count)")
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(showAllChanges ? state.changes : Array(state.changes.prefix(12))) { change in
                        HStack(spacing: 10) {
                            Text(Self.shortStatus(change.status)).font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundStyle(Self.statusColor(change.status)).frame(width: 14)
                            Text(change.path).font(.system(size: 12, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 0)
                            Button { confirmDiscard([change], all: false) } label: { Image(systemName: "arrow.uturn.backward").font(.system(size: 11)) }
                                .buttonStyle(SubtleButtonStyle(destructive: true)).help("Discard this change…").disabled(state.busy)
                        }
                        .padding(.leading, 8).padding(.trailing, 4)
                        .frame(height: 30)
                        .background(Color.primary.opacity(hoveredChange == change.id ? 0.06 : 0), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .contentShape(Rectangle())
                        .onHover { hoveredChange = $0 ? change.id : (hoveredChange == change.id ? nil : hoveredChange) }
                        .onTapGesture { onOpenDiff(change) }
                        .help("Show what changed in \(change.path)")
                        .accessibilityAddTraits(.isButton)
                    }
                    if state.changes.count > 12 {
                        Button(showAllChanges ? "Show fewer" : "…and \(state.changes.count - 12) more") { showAllChanges.toggle() }
                            .buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(.secondary).padding(.top, 2)
                    }
                }
                TextField(emptyMessageHint, text: $message, axis: .vertical).lineLimit(1...4)
                    .textFieldStyle(.plain).font(.system(size: 13))
                    .padding(12).background(inset, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                HStack {
                    Button("Discard all…") { confirmDiscard(state.changes, all: true) }
                        .buttonStyle(SubtleButtonStyle(destructive: true)).font(.system(size: 12)).disabled(state.busy)
                        .padding(.leading, -7)
                    Spacer()
                    Button(state.writingMessage ? "Writing…" : "Save as new version") {
                        Task { await control.saveVersion(app, message: message); message = "" }
                    }.buttonStyle(PrimaryButtonStyle()).disabled(state.busy)
                }
            } else {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle").foregroundStyle(.secondary)
                    Text("All changes saved").font(.system(size: 13)).foregroundStyle(.secondary)
                }
            }
            if state.discardedCount > 0 {
                Button { Task { await control.undoDiscard(app) } } label: {
                    OptionsRowLabel(title: "Restore discarded changes (\(state.discardedCount))", icon: "arrow.uturn.backward.circle")
                }
                .buttonStyle(OptionsRowStyle()).disabled(state.busy).padding(.horizontal, -8)
            }
        }
    }

    private var emptyMessageHint: String {
        AppStore.shared.settings.aiCommitMessages ?? true
            ? "Describe the change, or leave empty for AI"
            : "Describe the change (default: \(Self.suggestedMessage(state.changes)))"
    }

    private static func shortStatus(_ status: String) -> String {
        switch status.lowercased() {
        case let s where s.hasPrefix("add") || s.hasPrefix("new") || s.hasPrefix("untracked"): "A"
        case let s where s.hasPrefix("del"): "D"
        default: "M"
        }
    }

    private static func statusColor(_ status: String) -> Color {
        switch shortStatus(status) {
        case "A": .green
        case "D": WorkspaceChrome.destructiveColor
        default: .orange
        }
    }

    private func confirmDiscard(_ discarded: [AppFileChange], all: Bool) {
        guard !state.busy, let first = discarded.first else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = all ? "Discard all \(discarded.count) uncommitted change\(discarded.count == 1 ? "" : "s")?"
            : "Discard the changes to \(first.path)?"
        let listed = discarded.prefix(8).map { "\($0.status) \($0.path)" }.joined(separator: "\n")
            + (discarded.count > 8 ? "\n…and \(discarded.count - 8) more" : "")
        alert.informativeText = "\(listed)\n\nThe files go back to the last saved version (\(state.versionLabel)); new files are removed from the app folder. Orc keeps a copy for 30 days, and you can restore it with Undo."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Discard")
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        Task { await control.discard(app, path: all ? nil : first.path) }
    }

    static func suggestedMessage(_ changes: [AppFileChange]) -> String {
        let names = changes.prefix(3).map { ($0.path as NSString).lastPathComponent }.joined(separator: ", ")
        return "Update \(names)" + (changes.count > 3 ? " and \(changes.count - 3) more" : "")
    }

    /// "max-moss-dev/orc-tasks" from an https or ssh GitHub URL.
    private static func repoName(_ url: String) -> String {
        var name = url
        for prefix in ["https://github.com/", "git@github.com:"] where name.hasPrefix(prefix) { name.removeFirst(prefix.count) }
        if name.hasSuffix(".git") { name.removeLast(4) }
        return name
    }

    private static func webURL(_ url: String) -> URL? {
        url.hasPrefix("https://") || url.hasPrefix("git@github.com:") ? URL(string: "https://github.com/" + repoName(url)) : nil
    }

    @ViewBuilder private var remote: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle("GitHub")
            if let url = state.remoteURL {
                HStack(spacing: 6) {
                    Button {
                        if let web = Self.webURL(url) { NSWorkspace.shared.open(web) }
                    } label: {
                        HStack(spacing: 6) {
                            Text(Self.repoName(url)).font(.system(size: 13)).lineLimit(1).truncationMode(.middle)
                            Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(SubtleButtonStyle()).help(url).padding(.leading, -7)
                    Spacer(minLength: 4)
                    Button { Task { await control.checkForUpdates(app) } } label: { Image(systemName: "arrow.clockwise").font(.system(size: 12)) }
                        .buttonStyle(ChromeButtonStyle()).foregroundStyle(.secondary).help("Check GitHub for updates").disabled(state.busy)
                }
                if state.updateAvailable {
                    HStack(spacing: 10) {
                        Image(systemName: "arrow.down.circle.fill").foregroundStyle(.blue)
                        Text(state.latestRemoteSubject ?? "New version available").font(.system(size: 12)).lineLimit(1)
                        Spacer(minLength: 4)
                        Button("Update") { Task { await control.pull(app) } }
                            .buttonStyle(PrimaryButtonStyle(compact: true)).disabled(state.busy || state.hasChanges)
                    }
                    if state.hasChanges {
                        Text("Save your changes before updating.").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
                if !state.hasUpstream || state.ahead > 0 {
                    Button { Task { await control.push(app) } } label: {
                        OptionsRowLabel(title: state.hasUpstream ? "Push \(state.ahead) version\(state.ahead == 1 ? "" : "s") to GitHub" : "Push to GitHub",
                                        icon: "arrow.up.circle")
                    }
                    .buttonStyle(OptionsRowStyle()).disabled(state.busy).padding(.horizontal, -8)
                } else if !state.updateAvailable {
                    Text("Up to date with GitHub").font(.system(size: 12)).foregroundStyle(.secondary)
                }
            } else {
                Text("Not on GitHub yet.").font(.system(size: 12)).foregroundStyle(.secondary)
                if let user = github.user {
                    HStack(spacing: 12) {
                        Toggle("Private", isOn: $isPrivate).toggleStyle(OrcCheckboxStyle())
                        Spacer()
                        Button("Create repo on \(user.login)") { Task { await control.createGitHubRepository(app, isPrivate: isPrivate) } }
                            .buttonStyle(PrimaryButtonStyle()).disabled(state.busy)
                    }
                } else {
                    Button { OrcSettings.open(.github) } label: { OptionsRowLabel(title: "Connect GitHub in Settings…", icon: "person.crop.circle.badge.plus") }
                        .buttonStyle(OptionsRowStyle()).padding(.horizontal, -8)
                }
                HStack(spacing: 10) {
                    TextField("or link an existing repo URL", text: $remoteURL).textFieldStyle(.plain).font(.system(size: 13))
                        .padding(11).background(inset, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    Button("Link") { Task { await control.linkRemote(app, url: remoteURL) } }
                        .buttonStyle(PrimaryButtonStyle()).disabled(remoteURL.isEmpty || state.busy)
                }
            }
        }
    }

    private var webState: WebPublishState { web.state(for: app) }

    /// Puts the app on the web through GitHub Pages: a link anyone can open on a phone or in a browser.
    @ViewBuilder private var webSite: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle("Web")
            if let url = webState.url {
                HStack(spacing: 6) {
                    Button { NSWorkspace.shared.open(url) } label: {
                        HStack(spacing: 6) {
                            Text(url.absoluteString.replacingOccurrences(of: "https://", with: "")).font(.system(size: 13)).lineLimit(1).truncationMode(.middle)
                            Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(SubtleButtonStyle()).help(url.absoluteString).padding(.leading, -7)
                    Spacer(minLength: 4)
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(url.absoluteString, forType: .string)
                    } label: { Image(systemName: "doc.on.doc").font(.system(size: 12)) }
                        .buttonStyle(ChromeButtonStyle()).foregroundStyle(.secondary).help("Copy the link")
                }
                if let date = webState.publishedAt {
                    Text("Published \(date.formatted(.relative(presentation: .named)))").font(.system(size: 12)).foregroundStyle(.secondary)
                }
            } else {
                Text("Not on the web yet.").font(.system(size: 12)).foregroundStyle(.secondary)
            }
            if let error = webState.error {
                Text(error).font(.system(size: 12)).foregroundStyle(WorkspaceChrome.destructiveColor).textSelection(.enabled)
            }
            if let notice = webState.notice {
                Text(notice).font(.system(size: 12)).foregroundStyle(.secondary).textSelection(.enabled)
            }
            if github.isConnected {
                Button { confirmPublish() } label: {
                    OptionsRowLabel(title: webState.busy ? "Publishing…" : (webState.url == nil ? "Publish to the web" : "Update the web version"),
                                    icon: "globe")
                }
                .buttonStyle(OptionsRowStyle()).disabled(webState.busy || state.busy).padding(.horizontal, -8)
            } else {
                Button { OrcSettings.open(.github) } label: { OptionsRowLabel(title: "Connect GitHub in Settings…", icon: "person.crop.circle.badge.plus") }
                    .buttonStyle(OptionsRowStyle()).padding(.horizontal, -8)
            }
        }
    }

    /// The first publish asks once: the site and its files are public.
    private func confirmPublish() {
        guard !webState.busy else { return }
        if webState.url == nil {
            let alert = NSAlert()
            alert.alertStyle = .informational
            alert.messageText = "Publish \(app.name) to the web?"
            alert.informativeText = "GitHub hosts it for free at a public link. Anyone with the link can open the app and read its files, so the repository must be public (a free GitHub account cannot host a private one). The backend's code and anything that looks like a secret are left out, and the publish stops if a secret is found."
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Publish")
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }
        Task { await web.publish(app) }
    }

    private var history: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                sectionTitle("Versions")
                Spacer(minLength: 8)
                Button { editing.toggle(); confirmDelete = nil; renaming = nil } label: {
                    HStack(spacing: 5) {
                        Image(systemName: editing ? "checkmark" : "pencil").font(.system(size: 10, weight: .semibold))
                        Text(editing ? "Done" : "Edit").font(.system(size: 12, weight: .medium))
                    }
                    .foregroundStyle(editing ? Color.primary : Color.secondary)
                    .padding(.horizontal, 9).frame(height: 24)
                    // On: a clear plate with an edge. Off: bare text that lights up on hover.
                    .background(Color.primary.opacity(editing ? 0.16 : 0), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.primary.opacity(editing ? 0.25 : 0), lineWidth: 0.5))
                }
                .buttonStyle(ChromeButtonStyle()).frame(height: 24)
                .help(editing ? "Done editing versions" : "Edit versions: rename or delete them")
            }
            if let deleted = state.deletedVersion {
                HStack(spacing: 8) {
                    Text("Deleted v\(deleted.number) \u{201C}\(deleted.subject)\u{201D}").font(.system(size: 12)).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 6)
                    Button("Undo") { Task { await control.undoDeleteVersion(app) } }
                        .buttonStyle(SubtleButtonStyle()).font(.system(size: 12)).disabled(state.busy || state.hasChanges)
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(state.versions.enumerated()), id: \.element.id) { index, version in
                    versionRow(version, current: index == 0)
                }
            }
            .padding(.horizontal, -8)
        }
    }

    /// One version. Hovering an older one offers Restore, which asks once inline before replacing the files.
    /// In edit mode every version shows Rename and Delete. The current version is lightly highlighted.
    private func versionRow(_ version: AppVersion, current: Bool) -> some View {
        let hovered = hoveredVersion == version.id
        let confirming = confirmRestore == version.id
        let deleting = confirmDelete == version.id
        let isRenaming = renaming == version.id
        let first = version.number == 1
        let plate = hovered || confirming || deleting || isRenaming ? 0.06 : (current ? 0.04 : 0)
        return HStack(alignment: .center, spacing: 12) {
            Text("v\(version.number)").font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(current ? Color.primary : Color.secondary).frame(width: 30, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                if isRenaming {
                    TextField("Version name", text: $renameText).modifier(OrcInsetField())
                        .onSubmit { commitRename(version) }
                } else {
                    Text(version.subject).font(.system(size: 13)).lineLimit(1).truncationMode(.tail)
                    HStack(spacing: 6) {
                        if let date = version.date { Text(Self.relative(date)).font(.system(size: 11)).foregroundStyle(.secondary) }
                        if current {
                            Text("Current").font(.system(size: 10, weight: .semibold)).foregroundStyle(.primary.opacity(0.8))
                                .padding(.horizontal, 6).padding(.vertical, 1)
                                .background(Color.primary.opacity(0.1), in: Capsule())
                        }
                    }
                }
            }
            if !isRenaming { Spacer(minLength: 6) }
            if isRenaming {
                Button("Cancel") { renaming = nil }.buttonStyle(SubtleButtonStyle()).font(.system(size: 12))
                Button("Save") { commitRename(version) }.buttonStyle(PrimaryButtonStyle(compact: true))
                    .disabled(renameText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } else if confirming {
                Button("Cancel") { confirmRestore = nil }.buttonStyle(SubtleButtonStyle()).font(.system(size: 12))
                Button("Restore") {
                    confirmRestore = nil
                    Task { await control.restore(app, to: version) }
                }
                .buttonStyle(PrimaryButtonStyle(compact: true))
            } else if deleting {
                Button("Cancel") { confirmDelete = nil }.buttonStyle(SubtleButtonStyle()).font(.system(size: 12))
                Button("Delete") {
                    confirmDelete = nil
                    Task { await control.deleteVersion(app, version) }
                }
                .buttonStyle(DestructiveButtonStyle())
            } else if editing {
                Button { renameText = version.subject; renaming = version.id } label: { Image(systemName: "pencil").font(.system(size: 11)) }
                    .buttonStyle(SubtleButtonStyle()).disabled(state.busy)
                    .help("Rename this version")
                if !first {
                    Button { confirmDelete = version.id } label: { Image(systemName: "trash").font(.system(size: 11)) }
                        .buttonStyle(SubtleButtonStyle(destructive: true))
                        .disabled(state.busy || state.hasChanges)
                        .help(state.hasChanges ? "Save or discard the current changes first" : "Remove this version from the history. Later versions stay.")
                }
            } else if hovered && !current {
                Button("Restore…") { confirmRestore = version.id }
                    .buttonStyle(SubtleButtonStyle()).font(.system(size: 12))
                    .disabled(state.busy || state.hasChanges)
                    .help(state.hasChanges ? "Save or discard the current changes first" : "Make this the app's current version")
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 8)
        .background(Color.primary.opacity(plate), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(alignment: .leading) {
            if current { Capsule().fill(Color.primary.opacity(0.55)).frame(width: 2.5, height: 22).offset(x: -1) }
        }
        .contentShape(Rectangle())
        .onHover { hoveredVersion = $0 ? version.id : (hoveredVersion == version.id ? nil : hoveredVersion) }
        .help(version.subject)
    }

    private func commitRename(_ version: AppVersion) {
        let text = renameText
        renaming = nil
        Task { await control.renameVersion(app, version, to: text) }
    }

    private static func relative(_ date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return formatter.localizedString(for: date, relativeTo: Date())
    }
}

/// Shown above the app: the agent changed files, or GitHub has a newer version.
struct AppVersionBanner: View {
    let app: MiniAppDefinition
    @ObservedObject private var control = AppVersionControl.shared
    @ObservedObject private var tests = AppTestCenter.shared
    @Binding var showDetails: Bool
    /// The selected tab's colour, so the tab, this bar and the app read as one surface.
    var fill: Color = Color(nsColor: .windowBackgroundColor)

    var body: some View {
        let state = control.state(for: app)
        if state.updateAvailable {
            banner(icon: "arrow.down.circle.fill", tint: .blue,
                   text: "New version available" + (state.latestRemoteSubject.map { " · \($0)" } ?? ""),
                   action: state.hasChanges ? "Review" : "Update", disabled: false) {
                if state.hasChanges { showDetails = true } else { Task { await control.pull(app) } }
            }
        } else if state.hasChanges, tests.isBusy(app.id) {
            // The chat's change is not done until its tests pass; offer to save it only then.
            banner(icon: "checkmark.seal", tint: .secondary,
                   text: tests.running.contains(app.id) ? "Testing the change…" : "Fixing failed tests…",
                   action: "Details", disabled: false) { showDetails = true }
        } else if state.hasChanges {
            banner(icon: "square.and.pencil", tint: .orange,
                   text: "\(state.changes.count) changed file\(state.changes.count == 1 ? "" : "s") not saved as a version",
                   action: state.writingMessage ? "Writing…" : "Commit", disabled: state.busy) {
                Task { await control.saveVersion(app, message: "") }
            }
        } else if state.recentDiscard {
            banner(icon: "arrow.uturn.backward.circle.fill", tint: .secondary,
                   text: "Changes discarded. Orc kept a copy.", action: "Undo discard", disabled: state.busy,
                   onClose: { control.dismissDiscard(app) }) {
                Task { await control.undoDiscard(app) }
            }
        }
    }

    private func banner(icon: String, tint: Color, text: String, action: String, disabled: Bool,
                        onClose: (() -> Void)? = nil, perform: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(tint)
            Text(text).font(.system(size: 12)).lineLimit(1)
            Spacer(minLength: 8)
            Button("Details") { showDetails = true }.buttonStyle(.plain).foregroundStyle(.secondary).font(.system(size: 12))
            Button(action, action: perform).buttonStyle(PrimaryButtonStyle(compact: true)).disabled(disabled)
            if let onClose {
                Button(action: onClose) {
                    Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)).frame(width: 22, height: 22)
                }
                .buttonStyle(ChromeButtonStyle()).foregroundStyle(.secondary)
                .help("Hide. The discarded changes stay in the stash.")
                .accessibilityLabel("Hide")
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(fill)
        .overlay(alignment: .bottom) { Divider() }
    }
}

/// The GitHub mark, drawn from its 24×24 SVG path so it follows the text colour.
struct GitHubMark: Shape {
    private static let svg = "M12 .297c-6.63 0-12 5.373-12 12 0 5.303 3.438 9.8 8.205 11.385.6.113.82-.258.82-.577 0-.285-.01-1.04-.015-2.04-3.338.724-4.042-1.61-4.042-1.61C4.422 18.07 3.633 17.7 3.633 17.7c-1.087-.744.084-.729.084-.729 1.205.084 1.838 1.236 1.838 1.236 1.07 1.835 2.809 1.305 3.495.998.108-.776.417-1.305.76-1.605-2.665-.3-5.466-1.332-5.466-5.93 0-1.31.465-2.38 1.235-3.22-.135-.303-.54-1.523.105-3.176 0 0 1.005-.322 3.3 1.23.96-.267 1.98-.399 3-.405 1.02.006 2.04.138 3 .405 2.28-1.552 3.285-1.23 3.285-1.23.645 1.653.24 2.873.12 3.176.765.84 1.23 1.91 1.23 3.22 0 4.61-2.805 5.625-5.475 5.92.42.36.81 1.096.81 2.22 0 1.606-.015 2.896-.015 3.286 0 .315.21.69.825.57C20.565 22.092 24 17.592 24 12.297c0-6.627-5.373-12-12-12z"

    func path(in rect: CGRect) -> Path {
        var result = Path()
        let regex = try! NSRegularExpression(pattern: "-?(?:\\d+\\.?\\d*|\\.\\d+)|[MmCcLlZz]")
        let source = Self.svg as NSString
        let numbers = regex.matches(in: Self.svg, range: NSRange(location: 0, length: source.length)).map { source.substring(with: $0.range) }
        var index = 0
        var command: Character = "M"
        var point = CGPoint.zero
        func next() -> CGFloat { defer { index += 1 }; return CGFloat(Double(numbers[index]) ?? 0) }
        while index < numbers.count {
            if let letter = numbers[index].first, letter.isLetter { command = letter; index += 1 }
            switch command {
            case "M", "m":
                let (x, y) = (next(), next())
                point = command == "m" ? CGPoint(x: point.x + x, y: point.y + y) : CGPoint(x: x, y: y)
                result.move(to: point)
                command = command == "m" ? "l" : "L"
            case "L", "l":
                let (x, y) = (next(), next())
                point = command == "l" ? CGPoint(x: point.x + x, y: point.y + y) : CGPoint(x: x, y: y)
                result.addLine(to: point)
            case "C", "c":
                let r = command == "c"
                let base = r ? point : .zero
                let c1 = CGPoint(x: base.x + next(), y: base.y + next())
                let c2 = CGPoint(x: base.x + next(), y: base.y + next())
                let end = CGPoint(x: base.x + next(), y: base.y + next())
                result.addCurve(to: end, control1: c1, control2: c2)
                point = end
            default:
                result.closeSubpath()
            }
        }
        let scale = min(rect.width, rect.height) / 24
        return result.applying(CGAffineTransform(scaleX: scale, y: scale)).offsetBy(dx: rect.minX, dy: rect.minY)
    }
}
