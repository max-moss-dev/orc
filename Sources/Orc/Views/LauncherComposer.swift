import AppKit
import SwiftUI

enum LauncherMode: String, CaseIterable {
    case find = "Find"
    case github = "GitHub"
    case create = "Add New"
}

/// Drafts belong to the launcher tab, so browsing apps or switching tools preserves unfinished work.
struct LauncherDraft {
    var repository = ""
    var prompt = ""
    var worker: WorkerKind?
    var model: String?
    var island = false
}

struct LauncherComposer: View {
    let settings: AppSettings
    @Binding var mode: LauncherMode
    @Binding var draft: LauncherDraft
    @Binding var query: String
    @Binding var searchFocused: Bool
    var moveHighlight: (Int) -> Void
    var openHighlighted: () -> Void
    var create: (String, WorkerKind, String) -> Void
    var importRepository: (String) async throws -> Void

    @State private var pickingModel = false
    @State private var importRequest: UUID?
    @State private var importError: String?
    @FocusState private var editorFocus: LauncherMode?

    private var worker: WorkerKind {
        draft.worker ?? WorkerKind.chatEngine(chosen: settings.chatWorker) { $0.chatExecutable != nil }
    }

    private var models: [ChatModelOption] { worker.chatModels }
    private var model: String {
        let preferred = settings.defaultChatModels?[worker.rawValue] ?? worker.defaultChatModel
        return WorkerKind.resolvedChatModel(draft.model, in: models, default: preferred)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 4) {
                ForEach(LauncherMode.allCases, id: \.self) { item in
                    Button {
                        mode = item
                        searchFocused = item == .find
                        editorFocus = item == .find ? nil : item
                    } label: {
                        HStack(spacing: 6) {
                            if item == .github { GitHubMark().frame(width: 14, height: 14) }
                            else { Image(systemName: item == .find ? "magnifyingglass" : "plus").frame(width: 14) }
                            Text(item.rawValue)
                        }
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 10).frame(height: 28)
                        .foregroundStyle(item == mode ? Color.primary : .secondary)
                        .background(Color.primary.opacity(item == mode ? 0.09 : 0), in: Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(item == mode ? .isSelected : [])
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                switch mode {
                case .find: findField
                case .github: githubField
                case .create: creationField
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(Color.primary.opacity(0.11), lineWidth: 0.75))
        }
        .onChangeCompat(of: mode) { value in
            pickingModel = false
            if value != .github { importRequest = nil }
            editorFocus = value == .find ? nil : value
        }
    }

    private var findField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            LauncherSearchField(text: $query, focused: $searchFocused, placeholder: "Find an app…",
                                onTab: moveHighlight, onSubmit: openHighlighted)
                .frame(height: 23)
            if !query.isEmpty {
                Button { query = ""; searchFocused = true } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain).help("Clear search").accessibilityLabel("Clear search")
            }
        }
    }

    @ViewBuilder private var githubField: some View {
        HStack(spacing: 10) {
            GitHubMark().frame(width: 17, height: 17).foregroundStyle(.secondary)
            TextField("GitHub URL or owner/repository", text: $draft.repository)
                .textFieldStyle(.plain).focused($editorFocus, equals: .github)
                .accessibilityLabel("GitHub repository")
                .disabled(importRequest != nil)
                .onSubmit(startImport)
            Button(importRequest == nil ? "Import" : "Importing…", action: startImport)
                .buttonStyle(PrimaryButtonStyle(compact: true))
                .disabled(importRequest != nil || draft.repository.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .task(id: importRequest) {
            guard let request = importRequest else { return }
            do { try await importRepository(draft.repository) }
            catch { if !Task.isCancelled { importError = error.localizedDescription } }
            if importRequest == request { importRequest = nil }
        }
        if let importError { Text(importError).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
    }

    private func startImport() {
        guard importRequest == nil, !draft.repository.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        importError = nil
        importRequest = UUID()
    }

    @ViewBuilder private var creationField: some View {
        ZStack(alignment: .topLeading) {
            if draft.prompt.isEmpty {
                Text("Describe the app you want to build…").foregroundStyle(.tertiary)
                    .padding(.horizontal, 5).padding(.top, 1).allowsHitTesting(false)
            }
            TextEditor(text: $draft.prompt)
                .font(.system(size: 14)).scrollContentBackground(.hidden)
                .focused($editorFocus, equals: .create).accessibilityLabel("App description")
        }
        .frame(height: 56)
        HStack(spacing: 12) {
            Button { pickingModel.toggle() } label: {
                HStack(spacing: 5) {
                    Text(worker.chatName).foregroundStyle(.secondary)
                    Text(models.first { $0.id == model }?.name ?? model).lineLimit(1)
                    Image(systemName: pickingModel ? "chevron.up" : "chevron.down").font(.system(size: 9))
                }.font(.system(size: 12))
            }
            .buttonStyle(.plain).help("Choose provider and model")
            .accessibilityLabel("Choose provider and model, \(worker.chatName), \(model)")
            Toggle("Island", isOn: $draft.island).toggleStyle(OrcCheckboxStyle())
                .help("Give the app a Mac Island surface")
            Spacer()
            Button("Create App", action: startCreation)
                .buttonStyle(PrimaryButtonStyle(compact: true))
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(draft.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || worker.chatExecutable == nil)
        }
        if pickingModel {
            Divider()
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 1) {
                    OptionsSectionTitle(title: "Provider")
                    ForEach(WorkerKind.allCases) { option in
                        OptionsRow(title: option.chatName, checked: worker == option) {
                            draft.worker = option
                            draft.model = nil
                        }
                    }
                }.frame(width: 146)
                VStack(alignment: .leading, spacing: 1) {
                    OptionsSectionTitle(title: "Model")
                    ScrollView {
                        VStack(spacing: 1) {
                            ForEach(models) { option in
                                OptionsRow(title: option.name, checked: model == option.id) {
                                    draft.model = option.id
                                    pickingModel = false
                                    editorFocus = .create
                                }
                            }
                        }
                    }.frame(height: min(CGFloat(models.count) * 32, 125))
                }
            }
        }
        if worker.chatExecutable == nil {
            Text(worker.installHint).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
        }
    }

    private func startCreation() {
        let description = draft.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !description.isEmpty, worker.chatExecutable != nil else { return }
        let island = draft.island ? "\n\nInclude a Mac Island surface. Give it a compact layout or live status suited to this app." : ""
        create("Build a new Orc mini app.\n\n" + description + island, worker, model)
    }
}
