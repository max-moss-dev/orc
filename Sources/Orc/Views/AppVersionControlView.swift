import SwiftUI

/// Popover with the selected app's versions, pending changes and GitHub repository.
struct AppVersionControlView: View {
    let app: MiniAppDefinition
    @ObservedObject private var control = AppVersionControl.shared
    @ObservedObject private var github = GitHubAccountService.shared
    @State private var message = ""
    @State private var remoteURL = ""
    @State private var isPrivate = true

    private var state: AppRepoState { control.state(for: app) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    HStack(spacing: 8) {
                        GitHubMark().fill(Color.primary).frame(width: 16, height: 16)
                        Text("\(app.name) · \(state.versionLabel)").font(.headline)
                    }
                    Spacer()
                    if state.busy {
                        if state.writingMessage { Text("Writing commit message…").font(.caption).foregroundStyle(.secondary) }
                        ProgressView().controlSize(.small)
                    }
                }
                if let error = state.error {
                    Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled)
                }
                if let notice = state.notice {
                    Text(notice).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
                changes
                discarded
                Divider()
                remote
                Divider()
                history
            }.padding(16)
        }
        .frame(width: 380, height: 520)
        .task { await control.refresh(app) }
    }

    private var changes: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(state.hasChanges ? "Uncommitted changes (\(state.changes.count))" : "No uncommitted changes")
                    .font(.subheadline.weight(.medium))
                Spacer()
                if state.hasChanges {
                    Button("Discard all…") { confirmDiscard(state.changes, all: true) }
                        .buttonStyle(.link).font(.caption).disabled(state.busy)
                }
            }
            ForEach(state.changes.prefix(12)) { change in
                HStack(spacing: 8) {
                    Text(change.status).font(.caption2).foregroundStyle(.secondary).frame(width: 52, alignment: .leading)
                    Text(change.path).font(.system(size: 11, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                    Button { confirmDiscard([change], all: false) } label: { Image(systemName: "arrow.uturn.backward") }
                        .buttonStyle(.plain).foregroundStyle(.secondary).help("Discard this change…").disabled(state.busy)
                }
                .contextMenu { Button("Discard this change…") { confirmDiscard([change], all: false) }.disabled(state.busy) }
            }
            if state.changes.count > 12 { Text("…and \(state.changes.count - 12) more").font(.caption).foregroundStyle(.secondary) }
            if state.hasChanges {
                TextField("Describe the change", text: $message, axis: .vertical).lineLimit(1...3).textFieldStyle(.roundedBorder)
                Button(state.writingMessage ? "Writing commit message…" : "Commit as new version") {
                    Task { await control.saveVersion(app, message: message); message = "" }
                }.buttonStyle(PrimaryButtonStyle()).disabled(state.busy)
                Text(emptyMessageHint).font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private var emptyMessageHint: String {
        AppStore.shared.settings.aiCommitMessages ?? true
            ? "Leave empty and AI writes the message."
            : "Leave empty to use: \(Self.suggestedMessage(state.changes))"
    }

    @ViewBuilder private var discarded: some View {
        if state.discardedCount > 0 {
            HStack {
                Text("\(state.discardedCount) discarded change set\(state.discardedCount == 1 ? "" : "s") saved for 30 days")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Restore newest") { Task { await control.undoDiscard(app) } }
                    .buttonStyle(.link).font(.caption).disabled(state.busy)
            }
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

    @ViewBuilder private var remote: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("GitHub").font(.subheadline.weight(.medium))
            if let url = state.remoteURL {
                Text(url).font(.caption).foregroundStyle(.secondary).textSelection(.enabled).lineLimit(2)
                if state.updateAvailable {
                    Label("New version available (\(state.behind))", systemImage: "arrow.down.circle.fill").foregroundStyle(.blue)
                    if let subject = state.latestRemoteSubject { Text(subject).font(.caption).foregroundStyle(.secondary) }
                }
                HStack {
                    Button(state.hasUpstream ? "Push" + (state.ahead > 0 ? " (\(state.ahead))" : "") : "Push to GitHub") {
                        Task { await control.push(app) }
                    }.disabled(state.busy || (state.hasUpstream && state.ahead == 0))
                    Button("Pull update") { Task { await control.pull(app) } }
                        .disabled(state.busy || !state.updateAvailable)
                    Button("Check") { Task { await control.checkForUpdates(app) } }.disabled(state.busy)
                }
                if state.hasChanges && state.updateAvailable {
                    Text("Commit your changes before pulling.").font(.caption2).foregroundStyle(.secondary)
                }
            } else {
                Text("This app has no repository on GitHub yet.").font(.caption).foregroundStyle(.secondary)
                if let user = github.user {
                    Toggle("Private repository", isOn: $isPrivate).font(.caption)
                    Button("Create repo on \(user.login)") {
                        Task { await control.createGitHubRepository(app, isPrivate: isPrivate) }
                    }.disabled(state.busy)
                } else {
                    Text("Connect your GitHub account in Configuration to create one.").font(.caption).foregroundStyle(.secondary)
                    CompatSettingsLink { Text("Open Configuration") }
                }
                HStack {
                    TextField("or link an existing repo URL", text: $remoteURL).textFieldStyle(.roundedBorder)
                    Button("Link") { Task { await control.linkRemote(app, url: remoteURL) } }
                        .disabled(remoteURL.isEmpty || state.busy)
                }
            }
        }
    }

    private var history: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Versions").font(.subheadline.weight(.medium))
            ForEach(state.versions) { version in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("v\(version.number)").font(.system(size: 11, weight: .semibold, design: .monospaced)).frame(width: 34, alignment: .leading)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(version.subject).font(.system(size: 12)).lineLimit(2)
                        if let date = version.date { Text(date, style: .relative).font(.caption2).foregroundStyle(.secondary) }
                    }
                }
            }
        }
    }
}

/// Shown above the app: the agent changed files, or GitHub has a newer version.
struct AppVersionBanner: View {
    let app: MiniAppDefinition
    @ObservedObject private var control = AppVersionControl.shared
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
        } else if state.hasChanges {
            banner(icon: "square.and.pencil", tint: .orange,
                   text: "\(state.changes.count) changed file\(state.changes.count == 1 ? "" : "s") not saved as a version",
                   action: state.writingMessage ? "Writing…" : "Commit", disabled: state.busy) {
                Task { await control.saveVersion(app, message: "") }
            }
        } else if state.recentDiscard {
            banner(icon: "arrow.uturn.backward.circle.fill", tint: .secondary,
                   text: "Changes discarded. Orc kept a copy.", action: "Undo discard", disabled: state.busy) {
                Task { await control.undoDiscard(app) }
            }
        }
    }

    private func banner(icon: String, tint: Color, text: String, action: String, disabled: Bool, perform: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(tint)
            Text(text).font(.system(size: 12)).lineLimit(1)
            Spacer(minLength: 8)
            Button("Details") { showDetails = true }.buttonStyle(.plain).foregroundStyle(.secondary).font(.system(size: 12))
            Button(action, action: perform).buttonStyle(PrimaryButtonStyle(compact: true)).disabled(disabled)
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
