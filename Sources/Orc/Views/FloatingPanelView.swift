import AppKit
import SwiftUI

struct FloatingPanelView: View {
    @ObservedObject var store: AppStore
    @StateObject private var dictation = DictationService()
    @State private var draft = ""
    @State private var inputHeight: CGFloat = 36
    @State private var selectedTaskID: UUID?
    @State private var selectedMiniAppID: UUID?
    @State private var isChatCollapsed = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            HSplitView {
                if !isChatCollapsed {
                    VStack(spacing: 0) {
                        conversation
                        Divider()
                        composer
                    }
                    .frame(minWidth: 360, idealWidth: 460)
                }

                CompactTaskBoard(store: store, selectedTaskID: $selectedTaskID, selectedMiniAppID: $selectedMiniAppID)
                    .frame(minWidth: 420, idealWidth: 520)
            }
        }
        .background(.regularMaterial)
        .frame(minWidth: 980, minHeight: 680)
    }

    private var header: some View {
        HStack(spacing: 14) {
            Button {
                withAnimation(.snappy(duration: 0.18)) {
                    isChatCollapsed.toggle()
                }
            } label: {
                Image(systemName: isChatCollapsed ? "sidebar.left" : "sidebar.leading")
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help(isChatCollapsed ? "Show Chat" : "Collapse Chat")

            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.title3)
                    .foregroundStyle(.secondary)

                Text("Orc")
                    .font(.title3.bold())
            }

            StatusPill(text: "\(store.activeTasks.count) active", systemImage: "bolt.fill")
            StatusPill(text: "\(store.queuedTasks.count) queued", systemImage: "tray")

            Spacer()

            SettingsLink {
                Label("Settings", systemImage: "gearshape")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Settings")
        }
        .padding(16)
    }

    private var conversation: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(chatTitle)
                        .font(.headline)
                    if selectedTaskID != nil {
                        Text("Showing only messages linked to this task")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                if selectedTaskID != nil {
                    Button {
                        selectedTaskID = nil
                    } label: {
                        Label("All Chat", systemImage: "text.bubble")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Show all messages")
                }

                Button {
                    store.clearChat()
                } label: {
                    Label("Clear Chat", systemImage: "text.bubble")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Clear Chat")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(store.messages) { message in
                            if shouldShow(message) {
                                ChatBubble(message: message, taskTitle: taskTitle(for: message.taskID))
                                    .id(message.id)
                            }
                        }

                        if selectedTaskID == nil {
                            ForEach(store.activeTasks) { task in
                                ActiveTaskStrip(tasks: [task])
                                    .padding(.top, 4)
                            }
                        } else if filteredMessages.isEmpty {
                            ContentUnavailableView(
                                "No Task Messages",
                                systemImage: "text.bubble",
                                description: Text("This task does not have linked messages yet.")
                            )
                            .padding(.top, 24)
                        }
                    }
                    .padding(16)
                }
                .onChange(of: filteredMessages.count) {
                    scrollConversationToBottom(using: proxy)
                }
                .onChange(of: filteredMessages.last?.text ?? "") {
                    scrollConversationToBottom(using: proxy)
                }
            }
        }
    }

    private var chatTitle: String {
        if let selectedTaskID, let task = store.tasks.first(where: { $0.id == selectedTaskID }) {
            return task.title
        }
        return "Chat"
    }

    private var filteredMessages: [ChatMessage] {
        if let selectedTaskID {
            return store.messages.filter { $0.taskID == selectedTaskID }
        }
        return store.messages
    }

    private func shouldShow(_ message: ChatMessage) -> Bool {
        guard let selectedTaskID else { return true }
        return message.taskID == selectedTaskID
    }

    private func taskTitle(for taskID: UUID?) -> String? {
        guard selectedTaskID == nil, let taskID else { return nil }
        return store.tasks.first(where: { $0.id == taskID })?.title
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let message = dictation.statusMessage {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let selectedMiniApp {
                Label("App context: \(selectedMiniApp.name)", systemImage: "app.connected.to.app.below.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Label(store.projectPreview(for: draft, selectedMiniAppID: selectedMiniAppID), systemImage: "folder")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)

            HStack(spacing: 8) {
                Label(targetLabel, systemImage: selectedTaskID == nil ? "plus.circle" : "arrowshape.turn.up.left")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer()

                Text(contextEstimateLabel)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()

                if selectedTaskID != nil {
                    Button {
                        selectedTaskID = nil
                    } label: {
                        Label("New Task", systemImage: "plus")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            HStack(alignment: .bottom, spacing: 10) {
                ZStack(alignment: .topLeading) {
                    if draft.isEmpty {
                        Text("Message Orc...")
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .allowsHitTesting(false)
                    }

                    AutoGrowingMessageInput(
                        text: $draft,
                        height: $inputHeight,
                        onSubmit: submit
                    )
                    .frame(height: inputHeight)
                }
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 8))

                VStack(spacing: 8) {
                    Button {
                        dictation.toggle { transcript in
                            draft = transcript
                        }
                    } label: {
                        Label(dictation.isRecording ? "Stop" : "Dictate", systemImage: dictation.isRecording ? "stop.circle.fill" : "mic")
                            .frame(width: 64)
                    }
                    .help(dictation.isRecording ? "Stop Dictation" : "Dictate")

                    Button {
                        submitDirectTask()
                    } label: {
                        Label("Task", systemImage: "checklist")
                            .frame(width: 64)
                    }
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .help("Queue as a task directly")

                    Button {
                        submit()
                    } label: {
                        Label("Send", systemImage: "paperplane.fill")
                            .frame(width: 64)
                    }
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .help("Send")
                }
                .buttonStyle(.bordered)
            }

            if let mention = activeMention, !mentionSuggestions.isEmpty {
                mentionSuggestionsView(mention: mention)
            }
        }
        .padding(16)
    }

    private var targetLabel: String {
        if let selectedTaskID, let task = store.tasks.first(where: { $0.id == selectedTaskID }) {
            return "Adding to: \(task.title)"
        }
        if let selectedMiniApp {
            return "New task for app: \(selectedMiniApp.name)"
        }
        return "New task"
    }

    private var contextEstimateLabel: String {
        let draftTokens = max(0, draft.count / 4)
        if let selectedTaskID, let task = store.tasks.first(where: { $0.id == selectedTaskID }) {
            let taskTokens = max(1, (task.prompt.count + task.output.count) / 4)
            return "~\(taskTokens + draftTokens) tok"
        }
        if selectedMiniApp != nil {
            return draftTokens > 0 ? "~\(draftTokens + 80) tok" : "~80 tok"
        }
        return draftTokens > 0 ? "~\(draftTokens) tok" : ""
    }

    private var selectedMiniApp: MiniAppDefinition? {
        store.miniApp(with: selectedMiniAppID)
    }

    private var activeMention: ComposerMentionMatch? {
        ComposerMentionMatch(in: draft)
    }

    private var mentionSuggestions: [ComposerMentionSuggestion] {
        guard let activeMention else { return [] }
        return store.mentionSuggestions(for: activeMention.query)
    }

    private func submit() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            return
        }
        draft = ""
        store.submitUserInput(text, appendToTaskID: selectedTaskID, selectedMiniAppID: selectedMiniAppID)
    }

    private func submitDirectTask() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            return
        }
        draft = ""
        if let selectedTaskID {
            store.submitUserInput(text, appendToTaskID: selectedTaskID, selectedMiniAppID: selectedMiniAppID)
        } else {
            store.createDirectTask(text, selectedMiniAppID: selectedMiniAppID)
        }
    }

    @ViewBuilder
    private func mentionSuggestionsView(mention: ComposerMentionMatch) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Mention apps and tasks")
                .font(.caption)
                .foregroundStyle(.secondary)

            ForEach(mentionSuggestions.prefix(8)) { suggestion in
                Button {
                    applyMentionSuggestion(suggestion, match: mention)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: suggestion.systemImage)
                            .foregroundStyle(.secondary)
                            .frame(width: 18)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(suggestion.title)
                                .foregroundStyle(.primary)
                            Text("@\(suggestion.token) • \(suggestion.subtitle)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }

                        Spacer()

                        Text(suggestion.kind == .app ? "App" : "Task")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(10)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 10))
    }

    private func applyMentionSuggestion(_ suggestion: ComposerMentionSuggestion, match: ComposerMentionMatch) {
        draft.replaceSubrange(match.range, with: "@\(suggestion.token) ")
    }

    private func scrollConversationToBottom(using proxy: ScrollViewProxy) {
        guard let last = filteredMessages.last else { return }
        withAnimation {
            proxy.scrollTo(last.id, anchor: .bottom)
        }
    }
}

private struct ComposerMentionMatch {
    let range: Range<String.Index>
    let query: String

    init?(in text: String) {
        guard !text.isEmpty else { return nil }
        let searchStart = text.lastIndex(where: { $0.isWhitespace || $0.isNewline })
        let tokenStart = searchStart.map { text.index(after: $0) } ?? text.startIndex
        let token = String(text[tokenStart...])
        guard token.first == "@", !token.contains(where: { $0.isWhitespace || $0.isNewline }) else {
            return nil
        }
        range = tokenStart..<text.endIndex
        query = String(token.dropFirst())
    }
}

private struct AutoGrowingMessageInput: NSViewRepresentable {
    @Binding var text: String
    @Binding var height: CGFloat
    var onSubmit: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, height: $height, onSubmit: onSubmit)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = false
        scrollView.borderType = .noBorder

        let textView = MessageTextView()
        textView.delegate = context.coordinator
        textView.onSubmit = onSubmit
        textView.string = text
        textView.font = .systemFont(ofSize: NSFont.systemFontSize)
        textView.drawsBackground = false
        textView.isRichText = false
        textView.importsGraphics = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.textContainerInset = NSSize(width: 8, height: 8)
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        textView.autoresizingMask = [.width]

        scrollView.documentView = textView
        context.coordinator.textView = textView
        context.coordinator.recalculateHeight()
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? MessageTextView else { return }
        if textView.string != text {
            textView.string = text
        }
        textView.onSubmit = onSubmit
        context.coordinator.recalculateHeight()
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        @Binding private var text: String
        @Binding private var height: CGFloat
        private let onSubmit: () -> Void
        weak var textView: NSTextView?

        init(text: Binding<String>, height: Binding<CGFloat>, onSubmit: @escaping () -> Void) {
            _text = text
            _height = height
            self.onSubmit = onSubmit
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            text = textView.string
            recalculateHeight()
        }

        func recalculateHeight() {
            guard let textView else { return }
            textView.layoutManager?.ensureLayout(for: textView.textContainer!)
            let usedHeight = textView.layoutManager?.usedRect(for: textView.textContainer!).height ?? 20
            let verticalInset = textView.textContainerInset.height * 2
            let nextHeight = min(max(36, ceil(usedHeight + verticalInset)), 144)
            if abs(height - nextHeight) > 0.5 {
                DispatchQueue.main.async {
                    self.height = nextHeight
                }
            }
        }
    }
}

private final class MessageTextView: NSTextView {
    var onSubmit: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        let isReturn = event.keyCode == 36 || event.keyCode == 76
        let isShift = event.modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.shift)

        if isReturn && !isShift {
            onSubmit?()
            return
        }

        super.keyDown(with: event)
    }
}

private struct StatusPill: View {
    var text: String
    var systemImage: String

    var body: some View {
        Label(text, systemImage: systemImage)
            .font(.caption)
            .fontWeight(.medium)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(.thinMaterial, in: Capsule())
    }
}

private struct ChatBubble: View {
    var message: ChatMessage
    var taskTitle: String?

    var body: some View {
        HStack {
            if message.role == .user {
                Spacer(minLength: 40)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(label)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                if let taskTitle {
                    Label(taskTitle, systemImage: "checklist")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Text(message.text)
                    .textSelection(.enabled)
            }
            .padding(10)
            .background(background, in: RoundedRectangle(cornerRadius: 8))

            if message.role != .user {
                Spacer(minLength: 40)
            }
        }
    }

    private var label: String {
        switch message.role {
        case .user: "You"
        case .assistant: "PM"
        case .worker: "Worker"
        case .system: "System"
        }
    }

    private var background: AnyShapeStyle {
        switch message.role {
        case .user:
            AnyShapeStyle(.tint.opacity(0.18))
        case .worker:
            AnyShapeStyle(.orange.opacity(0.16))
        case .assistant, .system:
            AnyShapeStyle(.thinMaterial)
        }
    }
}

private struct ActiveTaskStrip: View {
    var tasks: [PMTask]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Working")
                .font(.caption.bold())
                .foregroundStyle(.secondary)

            ForEach(tasks) { task in
                HStack {
                    Image(systemName: task.status.systemImage)
                        .foregroundStyle(task.status == .blocked ? .orange : .blue)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(task.title)
                            .lineLimit(1)
                        Text("\(task.worker.displayName) in \(URL(fileURLWithPath: task.projectPath).lastPathComponent)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(8)
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }
}

private struct CompactTaskBoard: View {
    @ObservedObject var store: AppStore
    @Binding var selectedTaskID: UUID?
    @Binding var selectedMiniAppID: UUID?
    @State private var selectedSection: RightPanelSection = .tasks
    @State private var appsViewMode: AppsListViewMode = .grid

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Picker("Section", selection: $selectedSection) {
                ForEach(RightPanelSection.allCases) { section in
                    Label(section.title, systemImage: section.systemImage)
                        .tag(section)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(12)

            Divider()

            content
        }
    }

    @ViewBuilder
    private var content: some View {
        switch selectedSection {
        case .tasks:
            tasksSection
        case .apps:
            AppsPanel(store: store, selectedMiniAppID: $selectedMiniAppID, appsViewMode: $appsViewMode)
        }
    }

    private var tasksSection: some View {
        VStack(spacing: 0) {
            HStack {
                Label("Tasks", systemImage: "checklist")
                    .font(.headline)
                Spacer()
                Button {
                    store.clearCompleted()
                } label: {
                    Label("Clear Done", systemImage: "checkmark.circle")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Clear Completed")
            }
            .padding(12)

            Divider()

            List {
                ForEach(store.tasks) { task in
                    CompactTaskRow(
                        task: task,
                        store: store,
                        isSelected: selectedTaskID == task.id
                    ) {
                        selectedTaskID = selectedTaskID == task.id ? nil : task.id
                    }
                    .listRowSeparator(.hidden)
                }
            }
            .listStyle(.plain)
            .overlay {
                if store.tasks.isEmpty {
                    ContentUnavailableView(
                        "No Tasks",
                        systemImage: "tray",
                        description: Text("Send a message to create one.")
                    )
                }
            }
        }
    }

}

private enum RightPanelSection: String, CaseIterable, Identifiable {
    case tasks
    case apps

    var id: String { rawValue }

    var title: String {
        switch self {
        case .tasks: "Tasks"
        case .apps: "Apps"
        }
    }

    var systemImage: String {
        switch self {
        case .tasks: "checklist"
        case .apps: "square.grid.2x2"
        }
    }
}

private struct AppsPanel: View {
    @ObservedObject var store: AppStore
    @Binding var selectedMiniAppID: UUID?
    @Binding var appsViewMode: AppsListViewMode
    @State private var promptInput = ""
    @State private var appSearchText = ""

    private let gridColumns = [
        GridItem(.fixed(104), spacing: 30)
    ]

    private var miniApps: [MiniAppDefinition] {
        store.allMiniApps
    }

    private var filteredMiniApps: [MiniAppDefinition] {
        let query = appSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return miniApps }
        return miniApps.filter { miniApp in
            miniApp.name.localizedCaseInsensitiveContains(query)
                || miniApp.details.localizedCaseInsensitiveContains(query)
                || miniApp.kind.localizedCaseInsensitiveContains(query)
        }
    }

    private var selectedMiniApp: MiniAppDefinition? {
        guard let selectedMiniAppID else { return nil }
        return miniApps.first { $0.id == selectedMiniAppID }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()

            if let selectedMiniApp {
                appContent(selectedMiniApp)
            } else {
                appsListContent
            }
        }
    }

    private var header: some View {
        HStack {
            if let selectedMiniApp {
                Button {
                    selectedMiniAppID = nil
                } label: {
                    Label("All Apps", systemImage: "chevron.left")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .keyboardShortcut(.escape, modifiers: [])
                .help("Back to Apps")

                Text(selectedMiniApp.name)
                    .font(.headline)
                    .lineLimit(1)

                Spacer()
            } else {
                Label("Apps", systemImage: "square.grid.2x2")
                    .font(.headline)

                Spacer()

                if let status = store.runtimeMiniAppsStatus {
                    Text(status)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Button {
                    store.reloadRuntimeMiniApps()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Reload runtime apps")

                Button {
                    store.openRuntimeMiniAppsFolder()
                } label: {
                    Image(systemName: "folder")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Open runtime apps folder")

                Picker("View", selection: $appsViewMode) {
                    Label("List", systemImage: "list.bullet")
                        .tag(AppsListViewMode.list)
                    Label("Grid", systemImage: "square.grid.2x2")
                        .tag(AppsListViewMode.grid)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 92)
            }
        }
        .padding(12)
    }

    private var emptyState: some View {
        ContentUnavailableView(
            "No Apps",
            systemImage: "square.grid.2x2",
            description: Text("Add apps in Settings.")
        )
    }

    private var appsListContent: some View {
        VStack(spacing: 12) {
            TextField("Search apps", text: $appSearchText)
                .textFieldStyle(.roundedBorder)
                .padding(.horizontal, 16)
                .padding(.top, 14)

            if miniApps.isEmpty {
                emptyState
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if filteredMiniApps.isEmpty {
                ContentUnavailableView.search(text: appSearchText)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    switch appsViewMode {
                    case .list:
                        LazyVStack(spacing: 0) {
                            ForEach(filteredMiniApps) { miniApp in
                                miniAppListRow(miniApp)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.bottom, 12)
                    case .grid:
                        GeometryReader { proxy in
                            let columnCount = centeredColumnCount(for: proxy.size.width)
                            let gridWidth = centeredGridWidth(columnCount: columnCount)
                            HStack(alignment: .top, spacing: 0) {
                                Spacer(minLength: 0)
                                LazyVGrid(columns: Array(repeating: GridItem(.fixed(104), spacing: 30), count: columnCount), spacing: 22) {
                                    ForEach(filteredMiniApps) { miniApp in
                                        miniAppGridCard(miniApp)
                                    }
                                }
                                .frame(width: gridWidth)
                                Spacer(minLength: 0)
                            }
                            .padding(.top, 26)
                            .padding(.bottom, 18)
                        }
                        .frame(minHeight: 180)
                    }
                }
            }
        }
    }

    private func centeredColumnCount(for width: CGFloat) -> Int {
        let cardWidth: CGFloat = 104
        let spacing: CGFloat = 30
        let available = max(width - 44, cardWidth)
        let fitting = max(1, Int((available + spacing) / (cardWidth + spacing)))
        return max(1, min(filteredMiniApps.count, fitting))
    }

    private func centeredGridWidth(columnCount: Int) -> CGFloat {
        let cardWidth: CGFloat = 104
        let spacing: CGFloat = 30
        return CGFloat(columnCount) * cardWidth + CGFloat(max(0, columnCount - 1)) * spacing
    }

    private func miniAppListRow(_ miniApp: MiniAppDefinition) -> some View {
        Button {
            selectedMiniAppID = miniApp.id
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon(for: miniApp))
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .frame(width: 34, height: 34)

                VStack(alignment: .leading, spacing: 3) {
                    Text(miniApp.name)
                        .font(.headline)
                        .lineLimit(1)
                    if !miniApp.details.isEmpty {
                        Text(miniApp.details)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Text(miniApp.source.displayName)
                        .font(.caption2)
                        .foregroundStyle(miniApp.source == .builtIn ? Color.secondary : Color.accentColor)
                }

                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func miniAppGridCard(_ miniApp: MiniAppDefinition) -> some View {
        Button {
            selectedMiniAppID = miniApp.id
        } label: {
            VStack(spacing: 9) {
                Image(systemName: icon(for: miniApp))
                    .font(.system(size: 30, weight: .regular))
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
                    .frame(maxWidth: .infinity, alignment: .center)

                Text(miniApp.name)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity)

                Text(miniApp.source == .builtIn ? "Built in" : "Runtime")
                    .font(.caption2)
                    .foregroundStyle(miniApp.source == .builtIn ? Color.secondary : Color.accentColor)
            }
            .frame(width: 104)
            .frame(minHeight: 88, alignment: .top)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func appContent(_ miniApp: MiniAppDefinition) -> some View {
        if miniApp.runtimeWebManifest != nil {
            RuntimeWebAppHostView(store: store, miniApp: miniApp)
        } else if miniApp.runtimeManifest != nil {
            ScrollView {
                RuntimeMiniAppHostView(store: store, miniApp: miniApp)
                    .padding(12)
            }
        } else {
        switch miniApp.kind {
        case "clipboardHistory":
            ScrollView {
                ClipboardHistoryMiniApp(store: store)
                    .padding(12)
            }
        case "activeApps":
            ScrollView {
                ActiveAppsMiniApp(store: store)
                    .padding(12)
            }
        case "musicPlayer":
            ScrollView {
                MusicPlayerMiniApp(store: store)
                    .padding(12)
            }
        case "imageMinifier":
            ScrollView {
                ImageMinifierMiniApp(store: store)
                    .padding(12)
            }
        case "socialDownloader":
            ScrollView {
                SocialDownloaderMiniApp(store: store)
                    .padding(12)
            }
        default:
            PromptMiniAppFullView(store: store, miniApp: miniApp, input: $promptInput)
                .padding(12)
        }
        }
    }

    private func icon(for miniApp: MiniAppDefinition) -> String {
        let explicit = miniApp.icon.trimmingCharacters(in: .whitespacesAndNewlines)
        if !explicit.isEmpty {
            return explicit
        }
        switch miniApp.kind {
        case "clipboardHistory":
            return "doc.on.clipboard"
        case "activeApps":
            return "macwindow.badge.plus"
        case "musicPlayer":
            return "music.note"
        case "imageMinifier":
            return "photo"
        case "socialDownloader":
            return "arrow.down.circle"
        default:
            return "sparkles"
        }
    }
}

private enum AppsListViewMode: String, CaseIterable, Identifiable {
    case list
    case grid

    var id: String { rawValue }
}

private struct MiniAppsShelf: View {
    @ObservedObject var store: AppStore
    @Binding var draft: String
    @State private var expandedMiniAppID: UUID?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Apps")
                            .font(.headline)
                        Text("Open one mini app at a time.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }

                if store.allMiniApps.isEmpty {
                    ContentUnavailableView(
                        "No Mini Apps",
                        systemImage: "square.grid.2x2",
                        description: Text("Add reusable mini apps in Settings.")
                    )
                    .padding(.top, 24)
                } else {
                    ForEach(store.allMiniApps) { miniApp in
                        MiniAppCard(
                            store: store,
                            miniApp: miniApp,
                            draft: $draft,
                            isExpanded: expandedMiniAppID == miniApp.id
                        ) {
                            withAnimation(.snappy(duration: 0.18)) {
                                expandedMiniAppID = expandedMiniAppID == miniApp.id ? nil : miniApp.id
                            }
                        }
                    }
                }
            }
            .padding(12)
        }
    }
}

private struct MiniAppCard: View {
    @ObservedObject var store: AppStore
    var miniApp: MiniAppDefinition
    @Binding var draft: String
    var isExpanded: Bool
    var toggle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                toggle()
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: icon)
                        .font(.title3)
                        .frame(width: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(miniApp.name)
                            .font(.headline)
                        Text(miniApp.details)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Text(miniApp.source.displayName)
                            .font(.caption2)
                            .foregroundStyle(miniApp.source == .builtIn ? Color.secondary : Color.accentColor)
                    }
                    Spacer()
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                Divider()
                expandedContent
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(12)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14))
        .overlay {
            RoundedRectangle(cornerRadius: 14)
                .stroke(Color.primary.opacity(isExpanded ? 0.12 : 0.06), lineWidth: 1)
        }
    }

    @ViewBuilder
    private var expandedContent: some View {
        if miniApp.runtimeWebManifest != nil {
            RuntimeWebAppHostView(store: store, miniApp: miniApp)
        } else if miniApp.runtimeManifest != nil {
            RuntimeMiniAppHostView(store: store, miniApp: miniApp)
        } else {
        switch miniApp.kind {
        case "clipboardHistory":
            ClipboardHistoryMiniApp(store: store)
        case "activeApps":
            ActiveAppsMiniApp(store: store)
        case "musicPlayer":
            MusicPlayerMiniApp(store: store)
        case "imageMinifier":
            ImageMinifierMiniApp(store: store)
        case "socialDownloader":
            SocialDownloaderMiniApp(store: store)
        default:
            PromptMiniAppRow(store: store, miniApp: miniApp, draft: $draft)
        }
        }
    }

    private var icon: String {
        let explicit = miniApp.icon.trimmingCharacters(in: .whitespacesAndNewlines)
        if !explicit.isEmpty {
            return explicit
        }
        switch miniApp.kind {
        case "clipboardHistory":
            return "doc.on.clipboard"
        case "activeApps":
            return "macwindow.badge.plus"
        case "musicPlayer":
            return "music.note"
        case "imageMinifier":
            return "photo"
        case "socialDownloader":
            return "arrow.down.circle"
        default:
            return "sparkles"
        }
    }
}

private struct ActiveAppsMiniApp: View {
    @ObservedObject var store: AppStore
    @State private var searchText = ""
    @State private var expandedAppID: Int32?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Button {
                    store.refreshActiveApps()
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }

                Button {
                    store.resumeAllActiveApps()
                } label: {
                    Label("Resume All", systemImage: "play.circle")
                }

                Spacer()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Text("Sleep pauses the selected app and its child processes. Close asks the app to quit. Both affect the whole app, not one window.")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                metricSummary("Apps", value: "\(filteredApps.count)", systemImage: "app")
                metricSummary("Memory", value: memoryLabel(forMegabytes: filteredApps.compactMap(\.residentMemoryMB).reduce(0, +)), systemImage: "memorychip")
                metricSummary("CPU", value: String(format: "%.1f%%", filteredApps.compactMap(\.cpuPercent).reduce(0, +)), systemImage: "speedometer")
            }

            if let status = store.activeAppsStatus, !status.isEmpty {
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }

            TextField("Filter apps", text: $searchText)
                .textFieldStyle(.roundedBorder)

            if filteredApps.isEmpty {
                Text("No running apps found.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
            } else {
                VStack(spacing: 8) {
                    ForEach(Array(filteredApps.prefix(20))) { app in
                        appRow(app, isExpanded: expandedAppID == app.id)
                    }
                }
            }
        }
        .onAppear {
            store.refreshActiveApps()
        }
    }

    private var filteredApps: [ActiveAppSnapshot] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return store.activeApps }
        return store.activeApps.filter { app in
            app.name.localizedCaseInsensitiveContains(query)
                || app.displaySubtitle.localizedCaseInsensitiveContains(query)
                || app.windowTitles.contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    private func appRow(_ app: ActiveAppSnapshot, isExpanded: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                appIcon(for: app)
                    .frame(width: 28, height: 28)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(app.name)
                            .font(.headline)
                            .lineLimit(1)

                        if app.isActive {
                            Text("Active")
                                .font(.caption2)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.18), in: Capsule())
                        }

                        if app.isSuspended {
                            Text("Sleeping")
                                .font(.caption2)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.orange.opacity(0.18), in: Capsule())
                        }
                    }

                    Text(app.displaySubtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 2) {
                    Text(memoryLabel(for: app))
                        .font(.caption)
                    Text(cpuLabel(for: app))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .monospacedDigit()

                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 16)

                if app.isSuspended {
                    Button {
                        store.resumeActiveApp(app)
                    } label: {
                        Image(systemName: "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .help("Resume app")
                } else {
                    Button {
                        store.sleepActiveApp(app)
                    } label: {
                        Image(systemName: "pause.fill")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(app.processID == getpid())
                    .help("Sleep app and helper processes")
                }

                Button(role: .destructive) {
                    store.closeActiveApp(app)
                } label: {
                    Image(systemName: "xmark.circle")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(app.processID == getpid())
                .help("Close app")
            }
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.snappy(duration: 0.16)) {
                    expandedAppID = isExpanded ? nil : app.id
                }
            }

            if isExpanded, app.windowCount > 0 || !app.windowTitles.isEmpty {
                windowList(for: app)
            }

            if isExpanded {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 8)], alignment: .leading, spacing: 6) {
                    detailPill("Uptime", value: app.elapsedTime ?? launchDateLabel(for: app), systemImage: "clock")
                    detailPill("User", value: app.userName ?? "--", systemImage: "person")
                    detailPill("Windows", value: "\(app.windowCount)", systemImage: "macwindow")
                    detailPill("Processes", value: "\(app.helperProcessCount + 1)", systemImage: "cpu")
                    detailPill("Virtual", value: memoryLabel(forMegabytes: app.virtualMemoryMB), systemImage: "internaldrive")
                    detailPill("RAM", value: memoryPercentLabel(for: app), systemImage: "chart.pie")
                    if let state = app.state, !state.isEmpty {
                        detailPill("State", value: state, systemImage: "waveform.path.ecg")
                    }
                    if let path = app.executableURL?.path ?? app.bundleURL?.path {
                        detailPill("Path", value: URL(fileURLWithPath: path).lastPathComponent, systemImage: "folder")
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(9)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(height: 1)
        }
    }

    private func windowList(for app: ActiveAppSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Open Windows", systemImage: "macwindow")
                .font(.caption.bold())
                .foregroundStyle(.secondary)

            if app.windows.isEmpty {
                Text("No visible window titles.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(app.windows.prefix(6)) { window in
                    HStack(spacing: 8) {
                        Text(window.title.isEmpty ? "Window" : window.title)
                            .font(.caption)
                            .lineLimit(1)

                        Spacer()

                        Button {
                            store.focusActiveAppWindow(app, windowTitle: window.title)
                        } label: {
                            Label("Go", systemImage: "arrow.up.forward.app")
                        }
                        .controlSize(.small)

                        Button(role: .destructive) {
                            store.closeActiveAppWindow(app, windowTitle: window.title)
                        } label: {
                            Label("Close", systemImage: "xmark")
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
        .buttonStyle(.bordered)
    }

    private func metricSummary(_ title: String, value: String, systemImage: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(title, systemImage: systemImage)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption.bold())
                .monospacedDigit()
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func detailPill(_ title: String, value: String, systemImage: String) -> some View {
        Label {
            Text("\(title): \(value)")
                .lineLimit(1)
        } icon: {
            Image(systemName: systemImage)
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(.thinMaterial, in: Capsule())
    }

    @ViewBuilder
    private func appIcon(for app: ActiveAppSnapshot) -> some View {
        if let bundleURL = app.bundleURL {
            Image(nsImage: NSWorkspace.shared.icon(forFile: bundleURL.path))
                .resizable()
                .scaledToFit()
        } else {
            Image(systemName: "app.dashed")
                .font(.title2)
                .foregroundStyle(.secondary)
        }
    }

    private func memoryLabel(for app: ActiveAppSnapshot) -> String {
        memoryLabel(forMegabytes: app.residentMemoryMB)
    }

    private func memoryLabel(forMegabytes memory: Double?) -> String {
        guard let memory else { return "-- MB" }
        if memory >= 1024 {
            return String(format: "%.1f GB", memory / 1024)
        }
        return String(format: "%.0f MB", memory)
    }

    private func memoryPercentLabel(for app: ActiveAppSnapshot) -> String {
        guard let memoryPercent = app.memoryPercent else { return "--%" }
        return String(format: "%.1f%%", memoryPercent)
    }

    private func launchDateLabel(for app: ActiveAppSnapshot) -> String {
        guard let launchDate = app.launchDate else { return "--" }
        return launchDate.formatted(date: .omitted, time: .shortened)
    }

    private func cpuLabel(for app: ActiveAppSnapshot) -> String {
        guard let cpu = app.cpuPercent else { return "--% CPU" }
        return String(format: "%.1f%% CPU", cpu)
    }

    private func windowLabel(for app: ActiveAppSnapshot) -> String {
        let visibleTitles = app.windowTitles.prefix(3)
        if visibleTitles.isEmpty {
            return "\(app.windowCount) visible window\(app.windowCount == 1 ? "" : "s")"
        }
        return visibleTitles.joined(separator: " • ")
    }
}

private struct ImageMinifierMiniApp: View {
    @ObservedObject var store: AppStore
    @State private var quality = 0.72
    @State private var maxDimension = 1600.0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Pick images, resize the longest side, and export compressed JPEG copies.")
                .font(.caption)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 8) {
                Text("Quality: \(Int(quality * 100))%")
                    .font(.caption.bold())
                Slider(value: $quality, in: 0.2...0.9, step: 0.05)

                Text("Max side: \(Int(maxDimension)) px")
                    .font(.caption.bold())
                Slider(value: $maxDimension, in: 512...4096, step: 128)
            }

            HStack(spacing: 8) {
                Button {
                    store.minifyImages(quality: quality, maxDimension: Int(maxDimension))
                } label: {
                    Label("Choose Images", systemImage: "photo.badge.arrow.down")
                }
                .buttonStyle(.borderedProminent)

                Button {
                    store.openImageMinifierOutputFolder()
                } label: {
                    Label("Open Folder", systemImage: "folder")
                }
                .buttonStyle(.bordered)
            }
            .controlSize(.small)

            if let status = store.imageMinifierStatus, !status.isEmpty {
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            } else {
                Label(store.imageMinifierOutputPath, systemImage: "folder")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .textSelection(.enabled)
            }
        }
    }
}

private struct SocialDownloaderMiniApp: View {
    @ObservedObject var store: AppStore
    @State private var input = ""
    @State private var cookiesBrowser: YouTubeCookiesBrowser = .safari

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Paste a YouTube or Instagram URL. Uses yt-dlp and browser cookies when selected.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Picker("Cookies", selection: $cookiesBrowser) {
                ForEach(YouTubeCookiesBrowser.allCases) { browser in
                    Text(browser.displayName).tag(browser)
                }
            }
            .pickerStyle(.menu)
            .controlSize(.small)

            TextField("YouTube or Instagram URL", text: $input)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    startDownload()
                }

            HStack(spacing: 8) {
                Button {
                    startDownload()
                } label: {
                    Label("Download", systemImage: "arrow.down.circle")
                }
                .disabled(store.isVideoDownloading || input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                if store.isVideoDownloading {
                    Button {
                        store.cancelVideoDownload()
                    } label: {
                        Label("Stop", systemImage: "stop.fill")
                    }
                }

                Spacer()

                Button {
                    store.openVideoDownloadsFolder()
                } label: {
                    Label("Open Folder", systemImage: "folder")
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            if let status = store.videoDownloadStatus, !status.isEmpty {
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }

            Label(store.videoDownloadsPath, systemImage: "folder")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .textSelection(.enabled)
        }
    }

    private func startDownload() {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        input = ""
        store.downloadSocialVideo(value, cookiesBrowser: cookiesBrowser)
    }
}

private struct PromptMiniAppRow: View {
    @ObservedObject var store: AppStore
    var miniApp: MiniAppDefinition
    @Binding var draft: String

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(miniApp.name)
                    .font(.body)
                    .lineLimit(1)
                if !miniApp.details.isEmpty {
                    Text(miniApp.details)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer()

            Button {
                let input = draft
                draft = ""
                store.runMiniApp(miniApp, input: input)
            } label: {
                Label("Create Task", systemImage: "plus.circle")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(needsComposerInput && draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .help("Create a task from this mini app prompt")
        }
        .padding(8)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 8))
    }

    private var needsComposerInput: Bool {
        miniApp.promptTemplate.contains("{{input}}")
    }
}

private struct PromptMiniAppFullView: View {
    @ObservedObject var store: AppStore
    var miniApp: MiniAppDefinition
    @Binding var input: String

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !miniApp.details.isEmpty {
                Text(miniApp.details)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            TextField("Input", text: $input, axis: .vertical)
                .lineLimit(4...10)
                .textFieldStyle(.roundedBorder)

            HStack {
                Spacer()
                Button {
                    let currentInput = input
                    input = ""
                    store.runMiniApp(miniApp, input: currentInput)
                } label: {
                    Label("Create Task", systemImage: "plus.circle")
                }
                .buttonStyle(.borderedProminent)
                .disabled(needsInput && input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var needsInput: Bool {
        miniApp.promptTemplate.contains("{{input}}")
    }
}

private struct ClipboardHistoryMiniApp: View {
    @ObservedObject var store: AppStore

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Spacer()

                Button(role: .destructive) {
                    store.clearClipboardHistory()
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(store.clipboardHistory.isEmpty)
                .help("Clear Clipboard History")
            }

            if store.clipboardHistory.isEmpty {
                Text("Copy text anywhere on your Mac and it will appear here.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
            } else {
                ForEach(store.clipboardHistory.prefix(5)) { item in
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.text)
                                .font(.caption)
                                .lineLimit(2)
                                .textSelection(.enabled)
                            Text(item.copiedAt.formatted(date: .omitted, time: .shortened))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        Button {
                            store.copyClipboardItem(item)
                        } label: {
                            Image(systemName: "doc.on.doc")
                        }
                        .buttonStyle(.borderless)
                        .help("Copy")

                        Button(role: .destructive) {
                            store.removeClipboardItem(item)
                        } label: {
                            Image(systemName: "xmark")
                        }
                        .buttonStyle(.borderless)
                        .help("Remove")
                    }
                    .padding(6)
                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                }
            }
        }
    }
}

private struct MusicPlayerMiniApp: View {
    @ObservedObject var store: AppStore
    @State private var searchText = ""
    @State private var youtubeURL = ""
    @State private var cookiesBrowser: YouTubeCookiesBrowser = .safari
    @State private var selectedService: MusicServiceKind = .spotify

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            nowPlaying

            HStack(spacing: 8) {
                Button {
                    store.toggleMusicPlayback()
                } label: {
                    Label(store.isMusicPlaying ? "Pause" : "Play", systemImage: store.isMusicPlaying ? "pause.fill" : "play.fill")
                }

                Button {
                    store.stopMusic()
                } label: {
                    Label("Stop", systemImage: "stop.fill")
                }
                .disabled(store.currentMusicTrackID == nil)

                Spacer()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            serviceSearch
            youtubeDownload

            if store.musicTracks.isEmpty {
                Text("Search Spotify or Apple Music to add songs.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
            } else {
                VStack(spacing: 6) {
                    ForEach(store.musicTracks) { track in
                        HStack(spacing: 8) {
                            Image(systemName: trackIcon(for: track))
                                .foregroundStyle(.secondary)
                                .frame(width: 18)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(track.title)
                                    .font(.caption)
                                    .lineLimit(1)
                                Text(trackLocationLabel(for: track))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }

                            Spacer()

                            Button {
                                store.playMusicTrack(track)
                            } label: {
                                Image(systemName: "play.fill")
                            }
                            .buttonStyle(.borderless)

                            Button(role: .destructive) {
                                store.removeMusicTrack(track)
                            } label: {
                                Image(systemName: "xmark")
                            }
                            .buttonStyle(.borderless)
                        }
                        .padding(7)
                        .background(Color.secondary.opacity(store.currentMusicTrackID == track.id ? 0.14 : 0.08), in: RoundedRectangle(cornerRadius: 10))
                    }
                }
            }
        }
    }

    private var serviceSearch: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Service", selection: $selectedService) {
                ForEach([MusicServiceKind.spotify, .appleMusic]) { service in
                    Label(service.displayName, systemImage: service.systemImage)
                        .tag(service)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            HStack(spacing: 8) {
                TextField("Search \(selectedService.displayName)", text: $searchText)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        addSearch(openImmediately: true)
                    }

                Button {
                    addSearch(openImmediately: false)
                } label: {
                    Label("Add", systemImage: "plus")
                }
                .disabled(searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                Button {
                    addSearch(openImmediately: true)
                } label: {
                    Label("Play", systemImage: "play.fill")
                }
                .disabled(searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    private var youtubeDownload: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("Cookies", selection: $cookiesBrowser) {
                ForEach(YouTubeCookiesBrowser.allCases) { browser in
                    Text(browser.displayName).tag(browser)
                }
            }
            .pickerStyle(.menu)
            .controlSize(.small)

            HStack(spacing: 8) {
                TextField("YouTube URL or search", text: $youtubeURL)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        downloadYouTube()
                    }

                Button {
                    downloadYouTube()
                } label: {
                    Label("Search & Download", systemImage: "arrow.down.circle")
                }
                .disabled(store.isMusicDownloading || youtubeURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                if store.isMusicDownloading {
                    Button {
                        store.cancelMusicDownload()
                    } label: {
                        Label("Stop", systemImage: "stop.fill")
                    }
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            if let status = store.musicDownloadStatus, !status.isEmpty {
                Text(status)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
    }

    private func downloadYouTube() {
        let url = youtubeURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else { return }
        youtubeURL = ""
        store.downloadYouTubeAudio(url, cookiesBrowser: cookiesBrowser)
    }

    private func addSearch(openImmediately: Bool) {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        searchText = ""
        store.addMusicServiceSearch(query, service: selectedService, openImmediately: openImmediately)
    }

    private func trackLocationLabel(for track: MusicTrack) -> String {
        if !track.filePath.isEmpty {
            return URL(fileURLWithPath: track.filePath).deletingLastPathComponent().lastPathComponent
        }
        if let source = track.sourceURL, !source.isEmpty {
            return track.sourceKind ?? URL(string: source)?.host ?? "Source link"
        }
        return "Missing file or source"
    }

    private func trackIcon(for track: MusicTrack) -> String {
        if store.currentMusicTrackID == track.id && store.isMusicPlaying {
            return "speaker.wave.2.fill"
        }
        if let source = track.sourceURL, !source.isEmpty {
            return "link"
        }
        return "music.note"
    }

    private var nowPlaying: some View {
        let track = store.musicTracks.first(where: { $0.id == store.currentMusicTrackID })
        return HStack(spacing: 10) {
            Image(systemName: "music.note.list")
                .font(.title2)
                .frame(width: 34, height: 34)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))

            VStack(alignment: .leading, spacing: 2) {
                Text(track?.title ?? "No song selected")
                    .font(.headline)
                    .lineLimit(1)
                Text(store.isMusicPlaying ? "Playing" : "Idle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()
        }
    }
}

private struct CompactTaskRow: View {
    var task: PMTask
    @ObservedObject var store: AppStore
    var isSelected: Bool
    var select: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: task.status.systemImage)
                    .foregroundStyle(color)
                    .frame(width: 18)

                VStack(alignment: .leading, spacing: 3) {
                    Text(task.title)
                        .font(.body)
                        .lineLimit(2)

                    Text(summaryLine)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()
            }

            HStack(spacing: 8) {
                Text(task.status.displayName)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Spacer()

                if task.status == .running || task.status == .blocked || task.status == .queued {
                    Button(role: .destructive) {
                        store.stop(task)
                    } label: {
                        Label("Stop", systemImage: "stop.fill")
                    }
                    .help("Stop Task")
                }

                if task.status == .failed || task.status == .cancelled {
                    Button {
                        store.retry(task)
                    } label: {
                        Label("Retry", systemImage: "arrow.clockwise")
                    }
                    .help("Retry Task")
                }

                if task.status == .review {
                    Button {
                        store.markCompleted(task)
                    } label: {
                        Label("Complete", systemImage: "checkmark.circle.fill")
                    }
                    .help("Mark Completed")
                }

                Button(role: .destructive) {
                    store.remove(task)
                } label: {
                    Label("Remove", systemImage: "trash")
                }
                .help("Remove Task")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            if isSelected {
                Divider()
                CompactTaskExpandedDetails(task: task, store: store)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .onTapGesture {
            select()
        }
        .padding(.horizontal, 8)
        .background(isSelected ? Color.accentColor.opacity(0.14) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
        .contextMenu {
            if task.status == .running || task.status == .blocked || task.status == .queued {
                Button("Stop Task", role: .destructive) {
                    store.stop(task)
                }
            }
            if task.status == .failed || task.status == .cancelled {
                Button("Retry") {
                    store.retry(task)
                }
            }
            Button("Remove", role: .destructive) {
                store.remove(task)
            }
        }
    }

    private var color: Color {
        switch task.status {
        case .queued: .secondary
        case .running: .blue
        case .blocked: .orange
        case .review: .purple
        case .completed: .green
        case .failed: .red
        case .cancelled: .secondary
        }
    }

    private var summaryLine: String {
        let model = task.model.isEmpty ? "default model" : task.model
        let provider = task.provider.isEmpty ? task.worker.displayName : task.provider
        let folder = URL(fileURLWithPath: task.projectPath).lastPathComponent
        return "\(task.worker.displayName) / \(provider) / \(model) - \(folder)"
    }
}

private struct CompactTaskExpandedDetails: View {
    var task: PMTask
    @ObservedObject var store: AppStore

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Task name", text: titleBinding)
                .textFieldStyle(.roundedBorder)

            HStack(spacing: 8) {
                Picker("Worker", selection: workerBinding) {
                    ForEach(WorkerKind.allCases) { worker in
                        Text(worker.displayName).tag(worker)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 120)

                TextField("Model", text: modelBinding)
                    .textFieldStyle(.roundedBorder)

                TextField("Provider", text: providerBinding)
                    .textFieldStyle(.roundedBorder)
            }

            HStack(spacing: 8) {
                Label(URL(fileURLWithPath: task.projectPath).lastPathComponent, systemImage: "folder")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Button {
                    store.chooseProjectFolder(for: task)
                } label: {
                    Label("Folder", systemImage: "folder")
                }
                .controlSize(.small)
            }

            HStack {
                MetadataPill(text: task.createdAt.formatted(date: .abbreviated, time: .shortened), systemImage: "calendar")
                MetadataPill(text: "PID \(task.processID.map(String.init) ?? "-")", systemImage: "number")
                MetadataPill(text: contextLabel, systemImage: "text.word.spacing")
                Spacer()
                Button {
                    store.copyConversationHistory(for: task)
                } label: {
                    Label("Copy History", systemImage: "doc.on.doc")
                }
                .controlSize(.small)
                .disabled(store.messages(for: task.id).isEmpty)
                .help("Copy Task Conversation")
            }

            let history = store.messages(for: task.id).suffix(3)
            if !history.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Recent", systemImage: "clock")
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)

                    ForEach(Array(history)) { message in
                        Text(message.text)
                            .font(.caption)
                            .lineLimit(2)
                            .textSelection(.enabled)
                            .padding(6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
        }
        .padding(10)
        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
    }

    private var titleBinding: Binding<String> {
        Binding {
            task.title
        } set: { value in
            store.rename(task, to: value)
        }
    }

    private var workerBinding: Binding<WorkerKind> {
        Binding {
            task.worker
        } set: { value in
            store.updateWorker(task, worker: value)
        }
    }

    private var modelBinding: Binding<String> {
        Binding {
            task.model
        } set: { value in
            store.updateModel(task, model: value)
        }
    }

    private var providerBinding: Binding<String> {
        Binding {
            task.provider
        } set: { value in
            store.updateProvider(task, provider: value)
        }
    }

    private var contextLabel: String {
        let used = task.prompt.count + task.output.count
        let approxTokens = max(1, used / 4)
        return "\(approxTokens) tok"
    }
}

private struct MetadataPill: View {
    var text: String
    var systemImage: String

    var body: some View {
        Label(text, systemImage: systemImage)
            .font(.caption2)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(.thinMaterial, in: Capsule())
    }
}
