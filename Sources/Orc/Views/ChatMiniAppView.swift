import AppKit
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct ChatMiniAppView: View {
    @ObservedObject private var chat: ChatStore
    private let miniApp: MiniAppDefinition?
    private let onClose: (() -> Void)?
    @StateObject private var dictation = DictationService()
    @Binding private var draft: String
    @Binding private var files: [URL]
    @State private var focused = false
    @State private var modelMenuOpen = false
    @State private var addMenuOpen = false
    @State private var contextOpen = false
    @State private var scrolledAway = false
    @State private var historyOpen = false
    @State private var memoryOpen = false
    @State private var usageOpen = false
    @State private var engineMenuOpen = false
    @ObservedObject private var health = ChatEngineHealth.shared
    @ObservedObject private var appStore = AppStore.shared
    @ObservedObject private var limits = UsageLimits.shared
    @State private var inputHeight: CGFloat = 23
    @State private var focusRequest = 0
    @State private var pasteError: String?
    @State private var mentionQuery: String?
    @State private var mentionKind: ComposerMention.Kind?
    @State private var mentionIndex = 0
    @State private var insertion: MentionInsertion?
    @Environment(\.colorScheme) private var colorScheme

    init(chat: ChatStore? = nil, miniApp: MiniAppDefinition? = nil, onClose: (() -> Void)? = nil) {
        let chat = chat ?? ChatStore.shared
        self.chat = chat
        self.miniApp = miniApp
        self.onClose = onClose
        _draft = Binding(get: { chat.draft }, set: { chat.draft = $0 })
        _files = Binding(get: { chat.pendingAttachments }, set: { chat.pendingAttachments = $0 })
    }

    private var canvas: Color { colorScheme == .dark ? Color(white: 0.095) : Color(white: 0.99) }
    private var composerColor: Color { colorScheme == .dark ? Color(white: 0.155) : Color(white: 0.95) }
    var body: some View {
        Group {
            VStack(spacing: 0) {
                header
                transcript
                    .overlay(alignment: .bottom) {
                        // Softly hides text that scrolls close to the composer.
                        LinearGradient(colors: [canvas.opacity(0), canvas.opacity(0.92)], startPoint: .top, endPoint: .bottom)
                            .frame(height: 36).allowsHitTesting(false)
                    }
                if let error = chat.error {
                    Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled)
                        .padding(.horizontal, 28).padding(.vertical, 8)
                }
                if let pasteError {
                    Text(pasteError).font(.caption).foregroundStyle(.red).padding(.horizontal, 28)
                }
                if let status = dictation.statusMessage {
                    Text(status).font(.caption).foregroundStyle(.secondary).padding(.bottom, 6)
                }
                composer
            }
        }
        .background(canvas)
        .overlayPreferenceValue(HistoryButtonAnchorKey.self) { anchor in
            // Hangs below the history button, left edges aligned.
            GeometryReader { geometry in
                if historyOpen, let anchor {
                    let button = geometry[anchor]
                    ZStack(alignment: .topLeading) {
                        Color.black.opacity(0.001).onTapGesture { historyOpen = false }
                        let width = min(340, geometry.size.width - 24)
                        historyPanel
                            .frame(width: width)
                            .offset(x: max(12, min(button.minX, geometry.size.width - width - 12)), y: button.maxY + 4)
                            .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .topLeading)))
                    }
                    .onExitCommand { historyOpen = false }
                }
            }
        }
        .animation(.easeOut(duration: 0.12), value: historyOpen)
        .overlayPreferenceValue(UsageButtonAnchorKey.self) { anchor in
            // Hangs above the ring, right edges aligned.
            GeometryReader { geometry in
                if usageOpen, let anchor {
                    let button = geometry[anchor]
                    ZStack(alignment: .topLeading) {
                        Color.black.opacity(0.001).onTapGesture { usageOpen = false }
                        usagePanel
                            .padding(.trailing, max(0, geometry.size.width - button.maxX))
                            .frame(width: geometry.size.width, height: max(0, button.minY - 4), alignment: .bottomTrailing)
                            .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .bottomTrailing)))
                    }
                    .onExitCommand { usageOpen = false }
                }
            }
        }
        .animation(.easeOut(duration: 0.12), value: usageOpen)
        .overlayPreferenceValue(ContextButtonAnchorKey.self) { anchor in
            GeometryReader { geometry in
                if contextOpen, let anchor {
                    let button = geometry[anchor]
                    ZStack(alignment: .topLeading) {
                        Color.black.opacity(0.001).onTapGesture { contextOpen = false }
                        contextPanel
                            .padding(.trailing, max(0, geometry.size.width - button.maxX))
                            .frame(width: geometry.size.width, height: max(0, button.minY - 4), alignment: .bottomTrailing)
                            .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .bottomTrailing)))
                    }
                    .onExitCommand { contextOpen = false }
                }
            }
        }
        .animation(.easeOut(duration: 0.12), value: contextOpen)
        .overlayPreferenceValue(AddButtonAnchorKey.self) { anchor in
            // Opens upward from the plus button, left edges aligned.
            GeometryReader { geometry in
                if addMenuOpen, let anchor {
                    let button = geometry[anchor]
                    ZStack(alignment: .topLeading) {
                        Color.black.opacity(0.001).onTapGesture { addMenuOpen = false }
                        addMenuPanel
                            .padding(.leading, max(0, button.minX))
                            .frame(width: geometry.size.width, height: max(0, button.minY - 4), alignment: .bottomLeading)
                            .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .bottomLeading)))
                    }
                    .onExitCommand { addMenuOpen = false }
                }
            }
        }
        .animation(.easeOut(duration: 0.12), value: addMenuOpen)
        .onReceive(NotificationCenter.default.publisher(for: .orcGrabScreenshot)) { note in
            if (note.object as? ChatStore) === chat { grabScreenshot() }
        }
        .overlayPreferenceValue(ModelButtonAnchorKey.self) { anchor in
            // Hangs above the model button, right edges aligned, wherever the composer sits.
            GeometryReader { geometry in
                if modelMenuOpen, let anchor {
                    let button = geometry[anchor]
                    ZStack(alignment: .topLeading) {
                        Color.black.opacity(0.001).onTapGesture { modelMenuOpen = false }
                        modelMenuPanel(placement: .choose(roomLeft: geometry.frame(in: .global).minX + button.maxX - Self.modelMenuWidth,
                                                          roomRight: geometry.size.width - button.maxX, width: 150))
                            .padding(.trailing, max(0, geometry.size.width - button.maxX))
                            .frame(width: geometry.size.width, height: max(0, button.minY - 4), alignment: .bottomTrailing)
                            .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .bottomTrailing)))
                    }
                    .onExitCommand { modelMenuOpen = false }
                }
            }
        }
        .animation(.easeOut(duration: 0.12), value: modelMenuOpen)
        .overlayPreferenceValue(EngineButtonAnchorKey.self) { anchor in
            // Hangs above the engine name, left edges aligned.
            GeometryReader { geometry in
                if engineMenuOpen, let anchor {
                    let button = geometry[anchor]
                    ZStack(alignment: .topLeading) {
                        Color.black.opacity(0.001).onTapGesture { engineMenuOpen = false }
                        engineMenuPanel
                            .padding(.leading, max(8, button.minX))
                            .frame(width: geometry.size.width, height: max(0, button.minY - 4), alignment: .bottomLeading)
                            .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .bottomLeading)))
                    }
                    .onExitCommand { engineMenuOpen = false }
                }
            }
        }
        .animation(.easeOut(duration: 0.12), value: engineMenuOpen)
        .onAppear { focused = true; chat.reloadHistory(); Task { await limits.refreshCodex(); await limits.refreshClaude(); await limits.refreshAntigravity(); await health.refresh() } }
        .animation(.easeOut(duration: 0.1), value: mentionItems.isEmpty)
        .onChangeCompat(of: focused) { isFocused in
            // Leaving the input closes the "@" list, after a beat so a click on one of its rows still lands.
            guard !isFocused else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { if !focused { mentionQuery = nil; mentionKind = nil } }
        }
        .onAppear { chat.viewAppeared() }
        .onDisappear { dictation.stop(); chat.viewDisappeared() }
    }

    private var header: some View {
        HStack(spacing: 8) {
            if let miniApp {
                Image(systemName: "bubble.left.and.bubble.right").foregroundStyle(.secondary)
                Text("\(miniApp.name) chat").font(.system(size: 12, weight: .semibold)).lineLimit(1)
            }
            Button { historyOpen.toggle() } label: {
                if miniApp != nil {
                    Image(systemName: "clock.arrow.circlepath")
                } else {
                    HStack(spacing: 5) {
                        Text(chat.current?.title ?? "New chat").font(.system(size: 13, weight: .medium)).lineLimit(1)
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
                    }
                    .foregroundStyle(.primary).padding(.horizontal, 8)
                }
            }
            .help(miniApp == nil ? "Chat history" : "App conversation history")
            .frame(maxWidth: miniApp == nil ? 320 : 28, alignment: .leading)
            .anchorPreference(key: HistoryButtonAnchorKey.self, value: .bounds) { $0 }
            Spacer()
            Button { memoryOpen.toggle() } label: { Image(systemName: "brain") }
                .help("Memory: what Chat remembers about you and your work").accessibilityLabel("Memory")
                .popover(isPresented: $memoryOpen, arrowEdge: .bottom) {
                    if let current = chat.current {
                        ChatMemoryEditor(memory: chat.memory, localScope: chat.localMemoryScope(for: current),
                                         localName: chat.localMemoryName(for: current))
                            .id(current.id)
                    }
                }
            Button { chat.newChat(); draft = ""; files = []; focused = true; focusRequest += 1 } label: {
                Label("New chat", systemImage: "plus").font(.system(size: 12, weight: .medium)).padding(.horizontal, 8)
            }.help("Start a new chat")
            if let onClose {
                Button(action: onClose) { Image(systemName: "xmark") }.help("Close app chat")
                    .accessibilityLabel("Close app chat")
            }
        }.buttonStyle(ChromeButtonStyle()).foregroundStyle(.secondary).padding(.horizontal, miniApp == nil ? 28 : 12).frame(height: 48)
    }

    private var transcript: some View {
        GeometryReader { viewport in
        ScrollViewReader { proxy in
            ScrollView {
                // Not lazy: rows grow while a reply streams, and a LazyVStack leaves rows blank until they are scrolled again.
                VStack(alignment: .leading, spacing: 32) {
                    if chat.current?.messages.isEmpty != false {
                        VStack(spacing: 12) {
                            Text(miniApp.map { "Chat about \($0.name)" } ?? "What can we work on?")
                                .font(.system(size: miniApp == nil ? 28 : 20, weight: .medium))
                            Text(miniApp == nil ? "Ask anything, or attach a file to get started." : "A dedicated conversation for this app.")
                                .font(.system(size: 14)).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity).padding(.top, 100).padding(.bottom, 80)
                    }
                    ForEach(chat.current?.messages ?? []) { message in
                        ChatResponseView(message: message, running: chat.running && message.id == chat.current?.messages.last?.id, engineName: chat.engine.chatName,
                                         onApproveShell: { chat.approveShell(message.id) }, onDenyShell: { chat.denyShell(message.id) },
                                         onMemoryToggle: { chat.toggleMemoryChange(message.id, change: $0) })
                            .id(message.id)
                    }
                    Color.clear.frame(height: 1).id("bottom")
                        .background(GeometryReader { marker in
                            Color.clear.preference(key: TranscriptBottomKey.self, value: marker.frame(in: .named("chatScroll")).maxY)
                        })
                }
                .padding(.horizontal, miniApp == nil ? 32 : 16).padding(.top, 20).padding(.bottom, 28)
                .frame(maxWidth: 900).frame(maxWidth: .infinity)
            }
            .coordinateSpace(name: "chatScroll")
            .onPreferenceChange(TranscriptBottomKey.self) { bottom in
                let away = bottom > viewport.size.height + 48
                if away != scrolledAway { scrolledAway = away }
            }
            .compatDefaultScrollAnchorBottom()
            .onChangeCompat(of: chat.current?.messages.count) { _ in proxy.scrollTo("bottom", anchor: .bottom) }
            .onChangeCompat(of: chat.selectedID) { _ in proxy.scrollTo("bottom", anchor: .bottom) }
            .overlay(alignment: .bottom) {
                if scrolledAway {
                    Button { withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("bottom", anchor: .bottom) } } label: {
                        Image(systemName: "arrow.down").font(.system(size: 13, weight: .semibold))
                            .frame(width: 32, height: 32)
                            .background(composerColor, in: Circle())
                            .overlay(Circle().strokeBorder(Color.primary.opacity(0.14)))
                            .shadow(color: .black.opacity(0.25), radius: 4, y: 1)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .padding(.bottom, 14)
                    .help("Scroll to the end")
                    .accessibilityLabel("Scroll to the end")
                    .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.15), value: scrolledAway)
        }
        }
    }

    private var composer: some View {
        let hasContent = !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !files.isEmpty
        return VStack(alignment: .leading, spacing: 8) {
            if let problem = health.problem(for: chat.engine) {
                EngineProblemView(engine: chat.engine, problem: problem)
            }
            // In the layout (not floating) so it can never run off the window; the transcript gives way while it is open.
            if !mentionItems.isEmpty {
                mentionPanel.transition(.opacity)
            }
            if !files.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(files, id: \.self) { file in
                            HStack(spacing: 6) {
                                Button {
                                    AttachmentPreviewController.shared.show(file)
                                } label: {
                                    HStack(spacing: 6) {
                                        if let preview = NSImage(contentsOf: file) {
                                            Image(nsImage: preview).resizable().scaledToFill()
                                                .frame(width: 28, height: 28).clipped()
                                                .clipShape(RoundedRectangle(cornerRadius: 6))
                                                .accessibilityLabel("Attached image preview")
                                        } else { Image(systemName: "doc") }
                                        Text(file.lastPathComponent.hasPrefix("Pasted image ") ? "Clipboard image" : file.lastPathComponent)
                                            .lineLimit(1).truncationMode(.middle).frame(maxWidth: 120)
                                    }.contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .help("Open full-size attachment")
                                .accessibilityLabel("Open full-size \(file.lastPathComponent)")
                                Button { files.removeAll { $0 == file } } label: {
                                    Image(systemName: "xmark").font(.system(size: 9, weight: .medium))
                                        .frame(width: 24, height: 24).contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .help("Remove \(file.lastPathComponent)")
                            }.font(.system(size: 11)).padding(6)
                                .help(file.lastPathComponent)
                                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 9))
                        }
                    }
                }
            }
            ForEach(Array(chat.queuedMessages.enumerated()), id: \.offset) { index, text in
                QueuedMessageRow(text: text,
                                 onSendNow: { chat.sendQueuedNow(index) },
                                 onEdit: { chat.removeQueued(index); draft = text; focused = true; focusRequest += 1 })
            }
            HStack(alignment: .bottom, spacing: 6) {
                Button { addMenuOpen.toggle() } label: {
                    Image(systemName: "plus").font(.system(size: 16, weight: .regular))
                }
                .help("Add a file or a screenshot")
                .anchorPreference(key: AddButtonAnchorKey.self, value: .bounds) { $0 }
                ZStack(alignment: .topLeading) {
                    if draft.isEmpty {
                        Text(chat.running ? "⏎ to queue a follow-up" : "Work with \(chat.engine.chatName)  ·  ⏎ to send")
                            .font(.system(size: 15)).foregroundStyle(.tertiary)
                            .padding(.top, 2).allowsHitTesting(false)
                    }
                    ChatComposerInput(text: $draft, height: $inputHeight, focused: $focused, focusRequest: focusRequest,
                                      onPasteImage: pasteImage, onSubmit: send,
                                      onMention: { query in
                                          if query != mentionQuery { mentionIndex = 0 }
                                          mentionQuery = query
                                          if query == nil { mentionKind = nil }
                                      },
                                      onMentionKey: handleMentionKey, insertion: insertion)
                        .frame(height: inputHeight)
                }
                .padding(.vertical, max(0, (32 - inputHeight) / 2))
                if hasContent {
                    Button { send() } label: {
                        Image(systemName: "return")
                            .font(.system(size: 14, weight: .medium)).foregroundStyle(.primary)
                            .frame(width: 28, height: 28)
                    }
                    .help(chat.running ? "Queue message" : "Send message")
                } else if chat.running {
                    Button { chat.stop() } label: { Image(systemName: "stop.fill").font(.system(size: 13)) }
                        .help("Stop response")
                }
                Button {
                    let original = draft
                    dictation.toggle { transcript in
                        draft = original.isEmpty ? transcript : original + " " + transcript
                    }
                } label: {
                    Image(systemName: dictation.isRecording ? "mic.fill" : "mic")
                        .font(.system(size: 15)).foregroundStyle(dictation.isRecording ? Color.red : Color.primary)
                }.help(dictation.isRecording ? "Stop dictation" : "Dictate message")
            }
            .buttonStyle(ChromeButtonStyle())
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(composerColor, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(focused ? 0.14 : 0.07)))
            HStack(spacing: 8) {
                engineMenu
                if chat.engine != .antigravity {
                    let webOn = chat.current?.webAccess != false
                    Button { chat.toggleWebAccess() } label: {
                        Image(systemName: "globe")
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(webOn ? Color.accentColor : Color.secondary)
                            .frame(width: 26, height: 28)
                    }
                    .buttonStyle(.plain).modifier(ChromeHoverSurface())
                    .help(webOn ? "Internet and connected services are on in this chat. Click to turn them off."
                                : "Internet and connected services are off in this chat. Click to turn them on.")
                    .accessibilityLabel("Internet and connected services").accessibilityValue(webOn ? "On" : "Off")
                }
                Spacer(minLength: 8)
                modelMenu
                contextIndicator
                usageButton
            }
            .padding(.horizontal, 8)
        }
        // Same width and side padding as the transcript, so the bar lines up with the messages.
        .frame(maxWidth: 836).padding(.horizontal, miniApp == nil ? 32 : 16).padding(.bottom, miniApp == nil ? 22 : 12)
    }

    /// The engine that answers, with a warning dot when it cannot; opens the list to switch.
    private var engineMenu: some View {
        let problem = health.problem(for: chat.engine)
        return Button { engineMenuOpen.toggle(); Task { await health.refresh() } } label: {
            HStack(spacing: 5) {
                if problem != nil { Circle().fill(Color.orange).frame(width: 7, height: 7) }
                Text(chat.engine.chatName).font(.system(size: 12))
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6).frame(minHeight: 32)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).modifier(ChromeHoverSurface())
        .anchorPreference(key: EngineButtonAnchorKey.self, value: .bounds) { $0 }
        .help(problem == nil ? "Switch the engine that answers" : "\(chat.engine.chatName) needs attention")
        .accessibilityLabel("Engine: \(chat.engine.chatName)")
    }

    private var engineMenuPanel: some View {
        OptionsMenuSurface {
            OptionsSectionTitle(title: "Engine")
            ForEach(WorkerKind.allCases) { engine in
                let problem = health.problem(for: engine)
                OptionsRow(title: engine.chatName, checked: engine == chat.engine,
                           trailing: problem == .notInstalled ? "Not installed" : problem == .signedOut ? "Not signed in" : nil) {
                    if chat.current?.worker != nil { chat.setConversationWorker(engine) }
                    else { appStore.setChatWorker(engine) }
                    engineMenuOpen = false
                }
                // Only this chat's own reply holds the switch: its queued messages would go to the other engine.
                .disabled(chat.running && engine != chat.engine)
            }
            if chat.running {
                Text("This chat is answering. Switch when it finishes.").font(.system(size: 11)).foregroundStyle(.secondary)
                    .padding(.horizontal, 8).padding(.vertical, 4)
            }
        }
        .frame(width: 240)
    }

    /// Just the share of the context window the conversation fills, orange then red as it is time to start a new chat; opens the details.
    @ViewBuilder private var contextIndicator: some View {
        if let usage = chat.contextUsage {
            Button { contextOpen.toggle() } label: {
                Text("\(contextPercent(usage))%")
                    .font(.system(size: 12)).lineLimit(1)
                    .foregroundStyle(contextColor(usage))
                    .padding(.horizontal, 6).frame(minHeight: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain).modifier(ChromeHoverSurface())
            .anchorPreference(key: ContextButtonAnchorKey.self, value: .bounds) { $0 }
            .help("Context used")
            .accessibilityLabel("Context used: \(contextPercent(usage)) percent")
        }
    }

    private func contextPercent(_ usage: (used: Int, limit: Int)) -> Int {
        min(100, Int((Double(usage.used) / Double(usage.limit) * 100).rounded()))
    }

    private func contextColor(_ usage: (used: Int, limit: Int)) -> Color {
        let percent = contextPercent(usage)
        return percent >= 90 ? Color.red : percent >= 70 ? Color.orange : Color.secondary
    }

    private var contextPanel: some View {
        OptionsMenuSurface {
            OptionsSectionTitle(title: "Context window")
            if let usage = chat.contextUsage {
                let percent = Double(contextPercent(usage))
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Used").font(.system(size: 13))
                        Spacer(minLength: 8)
                        Text("\(ChatResponseView.compact(usage.used)) of \(ChatResponseView.compact(usage.limit)) tokens")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                        Text("\(Int(percent))%").font(.system(size: 12, weight: .medium, design: .monospaced))
                            .frame(width: 38, alignment: .trailing)
                    }
                    GeometryReader { bar in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.primary.opacity(0.12))
                            Capsule().fill(UsageBar.color(for: percent)).frame(width: max(4, bar.size.width * percent / 100))
                        }
                    }
                    .frame(height: 5)
                    HStack {
                        Text("Left").font(.system(size: 13))
                        Spacer(minLength: 8)
                        Text("\(ChatResponseView.compact(max(0, usage.limit - usage.used))) tokens").font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 8).padding(.vertical, 4)
                Text(percent >= 70 ? "The chat is getting long. Start a new chat for better answers." : "Measured at the last reply. Each message sends the whole conversation again.")
                    .font(.system(size: 11)).foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 8).padding(.top, 2).padding(.bottom, 4)
            }
        }
        .frame(width: 320)
    }

    /// A small ring with the share of the plan limit used; opens the limits panel.
    private var usageButton: some View {
        let snapshot = limits.snapshot(for: chat.engine)
        let shown = UsageLimits.windows(snapshot, for: chat.engine, model: chat.selectedModel).windows
        let peak = shown.map(\.percent).max() ?? 0
        return Button { usageOpen.toggle(); Task { await limits.refreshCodex(); await limits.refreshClaude(); await limits.refreshAntigravity() } } label: {
            ZStack {
                Circle().stroke(Color.primary.opacity(0.18), lineWidth: 2)
                Circle().trim(from: 0, to: CGFloat(peak / 100))
                    .stroke(UsageBar.color(for: peak), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 14, height: 14)
            .frame(width: 32, height: 32).contentShape(Rectangle())
        }
        .buttonStyle(.plain).modifier(ChromeHoverSurface())
        .anchorPreference(key: UsageButtonAnchorKey.self, value: .bounds) { $0 }
        .help(snapshot == nil ? "Plan limits" : "Plan limits: \(Int(peak.rounded()))% of the busiest window used")
        .accessibilityLabel("Plan limits")
    }

    private var usagePanel: some View {
        let snapshot = limits.snapshot(for: chat.engine)
        let shown = UsageLimits.windows(snapshot, for: chat.engine, model: chat.selectedModel)
        return OptionsMenuSurface {
            HStack {
                OptionsSectionTitle(title: "\(chat.engine.chatName) · " + (shown.group ?? "plan limits"))
                Spacer()
            }
            if let snapshot, !shown.windows.isEmpty {
                ForEach(shown.windows, id: \.label) { window in UsageBar(window: window) }
                Text("Updated \(Self.ago(snapshot.updatedAt))").font(.system(size: 11)).foregroundStyle(.tertiary)
                    .padding(.horizontal, 8).padding(.top, 2)
            } else {
                Text(chat.engine == .codex ? "Limits appear after Codex has run once." : chat.engine == .claude ? "Limits appear after the first reply." : "Limits load in a moment.")
                    .font(.system(size: 12)).foregroundStyle(.secondary).padding(.horizontal, 8).padding(.bottom, 6)
            }
        }
        .frame(width: 320)
    }

    private static func ago(_ date: Date) -> String {
        let seconds = Int(Date().timeIntervalSince(date))
        if seconds < 60 { return "just now" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return formatter.localizedString(for: date, relativeTo: Date())
    }

    private var modelMenu: some View {
        Button { modelMenuOpen.toggle() } label: {
            (Text(chat.selectedModelName) + Text(" " + WorkerKind.effortName(chat.effort)).foregroundColor(.secondary))
                .font(.system(size: 13)).lineLimit(1).fixedSize()
                .padding(.horizontal, 6).frame(minHeight: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(ChromeHoverSurface())
        .anchorPreference(key: ModelButtonAnchorKey.self, value: .bounds) { $0 }
        .help("Model and reasoning effort (applies from the next message)")
        .accessibilityLabel("Model: \(chat.selectedModelName), \(WorkerKind.effortName(chat.effort))")
    }

    /// Earlier conversations, newest first, in Orc's menu style.
    private var historyPanel: some View {
        OptionsMenuSurface {
            OptionsSectionTitle(title: "Chats")
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(chat.conversations) { conversation in
                        OptionsDeletableRow(title: conversation.title,
                                            icon: chat.isRunning(conversation.id) ? "ellipsis.circle" : nil,
                                            checked: conversation.id == chat.current?.id,
                                            canDelete: !chat.isRunning(conversation.id)) {
                            historyOpen = false
                            chat.select(conversation.id); files = []; draft = ""; focusRequest += 1
                        } delete: {
                            chat.delete(conversation.id)
                        }
                    }
                }
            }
            .frame(maxHeight: 360)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Opens upward from the model button, inside the chat, in Orc's menu style. Number keys pick a model while it is open.
    private static let modelMenuWidth: CGFloat = 230

    private func modelMenuPanel(placement: SubmenuPlacement) -> some View {
        OptionsMenuSurface {
            ForEach(Array(chat.models.enumerated()), id: \.element.id) { index, model in
                OptionsRow(title: model.name, checked: model.id == chat.selectedModel,
                           trailing: index < 9 ? "\(index + 1)" : nil) {
                    chat.selectModel(model.id)
                    modelMenuOpen = false
                }
                .keyboardShortcut(index < 9 ? KeyEquivalent(Character("\(index + 1)")) : KeyEquivalent("\u{0}"), modifiers: [])
            }
            Divider().padding(.vertical, 6).padding(.horizontal, 8)
            OptionsSubmenuRow(title: "Effort", trailing: WorkerKind.effortName(chat.effort), placement: placement) {
                ForEach(chat.reasoningLevels, id: \.self) { effort in
                    OptionsRow(title: WorkerKind.effortName(effort), checked: effort == chat.effort) {
                        chat.configure(effort: effort)
                        modelMenuOpen = false
                    }
                }
            }
        }
        .frame(width: Self.modelMenuWidth)
    }


    private var addMenuPanel: some View {
        OptionsMenuSurface {
            OptionsRow(title: "Add file", icon: "paperclip") { addMenuOpen = false; attachFiles() }
            OptionsRow(title: "Grab a screenshot", icon: "camera.viewfinder", trailing: "⌘⇧S") { addMenuOpen = false; grabScreenshot() }
            OptionsRow(title: "Style system", icon: "paintpalette", trailing: "@") { addMenuOpen = false; startMention(.style) }
            OptionsRow(title: "Zone or device", icon: "capsule.fill", trailing: "@") { addMenuOpen = false; startMention(.zone) }
        }
        .frame(width: 230)
    }

    // MARK: "@" list: style systems and zones

    private var mentionItems: [ComposerMention] {
        guard let mentionQuery else { return [] }
        return ComposerMention.matches(mentionQuery, kind: mentionKind)
    }

    private var mentionPanel: some View {
        let items = mentionItems
        let selected = min(mentionIndex, max(0, items.count - 1))
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        if index == 0 || items[index - 1].kind != item.kind {
                            OptionsSectionTitle(title: item.kind == .style ? "Style systems" : "Zones and devices")
                        }
                        Button { chooseMention(item) } label: {
                            HStack(spacing: 10) {
                                Image(systemName: item.icon).font(.system(size: 13)).frame(width: 18).foregroundStyle(.secondary)
                                Text(item.title).font(.system(size: 13)).foregroundStyle(.primary)
                                Spacer(minLength: 8)
                                Text(item.detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                            }
                            .padding(.horizontal, 8).frame(height: 30)
                            .background(Color.primary.opacity(index == selected ? 0.1 : 0), in: RoundedRectangle(cornerRadius: 7))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .id(item.id)
                    }
                }
            }
            .frame(maxHeight: 240)
            .fixedSize(horizontal: false, vertical: true)
            .onChange(of: selected) { _ in
                if items.indices.contains(selected) { proxy.scrollTo(items[selected].id) }
            }
        }
        .modifier(OptionsMenuChrome())
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func handleMentionKey(_ key: MentionKey) -> Bool {
        let items = mentionItems
        guard !items.isEmpty else { return false }
        switch key {
        case .up: mentionIndex = (min(mentionIndex, items.count - 1) + items.count - 1) % items.count
        case .down: mentionIndex = (min(mentionIndex, items.count - 1) + 1) % items.count
        case .accept: chooseMention(items[min(mentionIndex, items.count - 1)])
        case .cancel: mentionQuery = nil; mentionKind = nil
        }
        return true
    }

    private func chooseMention(_ item: ComposerMention) {
        insertion = MentionInsertion(text: "@\(item.token) ")
        mentionQuery = nil
        mentionKind = nil
        focused = true
        focusRequest += 1
    }

    /// The plus menu's route into the "@" list: types the "@" and shows one group.
    private func startMention(_ kind: ComposerMention.Kind) {
        if !draft.isEmpty, let last = draft.last, !last.isWhitespace { draft += " " }
        draft += "@"
        mentionKind = kind
        focused = true
        focusRequest += 1
    }

    private func grabScreenshot() {
        Task {
            if let url = await ScreenshotService.capture() { files.append(url); pasteError = nil; focused = true; focusRequest += 1 }
        }
    }

    private func attachFiles() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Attach"
        panel.message = "Choose images or UTF-8 text files (up to 1 MB each)."
        guard panel.runModal() == .OK else { return }
        for url in panel.urls where !files.contains(url) { files.append(url) }
    }

    private func pasteImage(_ pasteboard: NSPasteboard) -> Bool {
        do {
            let images = try ClipboardImageAttachment.save(from: pasteboard,
                directory: ChatConfiguration.directory.appendingPathComponent("Attachments", isDirectory: true))
            guard !images.isEmpty else { return false }
            files.append(contentsOf: images)
            pasteError = nil
            return true
        } catch {
            pasteError = "Could not attach clipboard image: \(error.localizedDescription)"
            return true
        }
    }

    private func send() {
        guard !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !files.isEmpty else { return }
        dictation.stop()
        let prompt = draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Describe the attached image." : draft
        chat.send(prompt, files: files)
        draft = ""; files = []; inputHeight = 23
        focused = true; focusRequest += 1
    }
}

/// Where the end of the transcript sits in the scroll view; far below the visible area when the user has scrolled up.
private struct TranscriptBottomKey: PreferenceKey {
    static var defaultValue: CGFloat = .infinity
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

private struct ContextButtonAnchorKey: PreferenceKey {
    static var defaultValue: Anchor<CGRect>?
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = value ?? nextValue() }
}

private struct AddButtonAnchorKey: PreferenceKey {
    static var defaultValue: Anchor<CGRect>?
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = value ?? nextValue() }
}

extension Notification.Name {
    /// ⌘⇧S: grab a screenshot into the chat named by the notification's object.
    static let orcGrabScreenshot = Notification.Name("OrcGrabScreenshot")
}

private struct HistoryButtonAnchorKey: PreferenceKey {
    static var defaultValue: Anchor<CGRect>?
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = value ?? nextValue() }
}

private struct UsageButtonAnchorKey: PreferenceKey {
    static var defaultValue: Anchor<CGRect>?
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = value ?? nextValue() }
}

/// One limit window: its name, when it resets, the percentage and a bar.
private struct UsageBar: View {
    let window: UsageWindow

    /// Neutral until the limit is close, then amber and red.
    static func color(for percent: Double) -> Color {
        percent >= 90 ? WorkspaceChrome.destructiveColor : percent >= 75 ? Color(red: 0.95, green: 0.7, blue: 0.3) : Color.primary.opacity(0.8)
    }

    private var reset: String {
        let formatter = DateFormatter()
        let soon = window.resetsAt.timeIntervalSinceNow < 20 * 3600
        formatter.setLocalizedDateFormatFromTemplate(soon ? "j:mm" : "EEE j:mm")
        return "Resets " + (soon ? "at " : "") + formatter.string(from: window.resetsAt)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(window.label).font(.system(size: 13))
                Spacer(minLength: 8)
                Text(reset).font(.system(size: 12)).foregroundStyle(.secondary)
                Text("\(Int(window.percent.rounded()))%").font(.system(size: 12, weight: .medium, design: .monospaced))
                    .frame(width: 38, alignment: .trailing)
            }
            GeometryReader { bar in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.12))
                    Capsule().fill(Self.color(for: window.percent)).frame(width: max(4, bar.size.width * window.percent / 100))
                }
            }
            .frame(height: 5)
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
    }
}

private struct EngineButtonAnchorKey: PreferenceKey {
    static var defaultValue: Anchor<CGRect>?
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = value ?? nextValue() }
}

private struct ModelButtonAnchorKey: PreferenceKey {
    static var defaultValue: Anchor<CGRect>?
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = value ?? nextValue() }
}

/// A message waiting behind the running reply: the whole text in a bubble, with copy, edit and send now under it.
private struct QueuedMessageRow: View {
    let text: String
    let onSendNow: () -> Void
    let onEdit: () -> Void
    @State private var copied = false

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            Text(text).font(.system(size: 15)).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
            HStack(spacing: 4) {
                Text("Queued").font(.system(size: 12)).foregroundStyle(.tertiary).padding(.trailing, 6)
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
                } label: { Image(systemName: copied ? "checkmark" : "square.on.square").font(.system(size: 13)) }
                    .buttonStyle(SubtleButtonStyle()).help("Copy message")
                Button(action: onEdit) { Image(systemName: "xmark").font(.system(size: 12, weight: .medium)) }
                    .buttonStyle(SubtleButtonStyle()).help("Cancel and edit message")
                Button(action: onSendNow) {
                    HStack(spacing: 5) { Image(systemName: "arrow.up").font(.system(size: 10, weight: .bold)); Text("Send now") }
                }
                .buttonStyle(SecondaryButtonStyle()).help("Stop the current reply and send this now")
            }
        }
    }
}

/// The app the chat just made or changed, as a card that opens it.
private struct OpenAppPill: View {
    let appID: UUID
    @State private var hovering = false
    // Watched, so the card follows the app list instead of showing what it was when the reply was drawn.
    @ObservedObject private var store = AppStore.shared

    var body: some View {
        let app = store.miniApp(with: appID)
        let tint = AppTint.color(for: app?.tintKey ?? "")
        Button {
            // The same app twice in a row is no change for the panel, so clear a stuck request first.
            if store.requestedMiniAppID == appID { store.requestedMiniAppID = nil }
            DispatchQueue.main.async { store.requestedMiniAppID = appID }
        } label: {
            HStack(spacing: 12) {
                AppIconImage(name: app?.icon.isEmpty == false ? app!.icon : "square.stack.3d.up")
                    .font(.system(size: 17, weight: .medium)).foregroundStyle(tint)
                    .frame(width: 38, height: 38)
                    .background(tint.opacity(0.17), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(app?.name ?? "App removed").font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    Text(app == nil ? "This app is no longer installed" : "Open app").font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 16)
                Image(systemName: "arrow.up.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .frame(minWidth: 260, alignment: .leading)
            .background(Color.primary.opacity(hovering && app != nil ? 0.09 : 0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(hovering && app != nil ? 0.18 : 0.09), lineWidth: 0.5))
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain).fixedSize(horizontal: true, vertical: false)
        .disabled(app == nil)
        .onHover { inside in
            guard inside != hovering else { return }
            hovering = inside
            // One steady hand over the whole card, pushed and popped in pairs so it cannot flicker or leak.
            if app != nil { if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() } }
        }
        .onDisappear { if hovering, app != nil { NSCursor.pop(); hovering = false } }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .accessibilityLabel("Open \(app?.name ?? "app")")
    }
}

/// One file of the app being written: a collapsed row with its name, size and state; it opens on the end of its code.
private struct BuildFileRow: View {
    let file: ChatBuildFile
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Button { open.toggle() } label: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: file.done ? "checkmark" : "pencil").font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color(red: 0.5, green: 0.72, blue: 0.98)).frame(width: 16)
                    Text(file.done ? "Wrote" : "Writing").font(.system(size: 13, weight: .medium))
                    Text(file.name).font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                    Text(ByteCountFormatter.string(fromByteCount: Int64(file.size), countStyle: .file))
                        .font(.system(size: 11)).foregroundStyle(.tertiary)
                    Spacer(minLength: 0)
                    Image(systemName: open ? "chevron.up" : "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).help(open ? "Hide the code" : "Show the end of the code")
            if open {
                Text(file.tail.split(separator: "\n", omittingEmptySubsequences: false).suffix(30).joined(separator: "\n"))
                    .font(.system(size: 11.5, design: .monospaced)).foregroundStyle(Color.primary.opacity(0.72))
                    .lineLimit(30).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .background(Color.black.opacity(0.22), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .padding(.leading, 24)
            }
        }
    }
}

/// A command the chat wants to run. The user sees exactly what it is and approves or denies it; nothing runs before that.
private struct ToolCallCard: View {
    let call: ChatToolCall
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { open.toggle() } label: {
                HStack(spacing: 8) {
                    if call.status == "running" { OrcLoader(size: 14) }
                    else { Image(systemName: call.status == "done" ? "wrench.and.screwdriver" : "exclamationmark.triangle").foregroundStyle(call.status == "done" ? Color.secondary : Color.orange) }
                    Text("\(call.tool) · \(call.appName)").font(.system(size: 13, weight: .medium))
                    Spacer()
                    if call.result != nil { Image(systemName: open ? "chevron.up" : "chevron.down").font(.system(size: 10)).foregroundStyle(.secondary) }
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            if open, let result = call.result {
                Text("Arguments: \(call.arguments)\n\n\(result)")
                    .font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary)
                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(12)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.08)))
    }
}

private struct ShellRequestCard: View {
    let request: ChatShellRequest
    let onApprove: () -> Void
    let onDeny: () -> Void
    @State private var showOutput = true

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "terminal").foregroundStyle(.secondary)
                Text(title).font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 0)
                if request.status == "running" { OrcLoader(size: 14) }
            }
            if let reason = request.reason, !reason.isEmpty {
                Text(reason).font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Text(request.command)
                .font(.system(size: 12.5, design: .monospaced)).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10).background(Color.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            if let folder = request.folder {
                Text("Runs in \(folder)").font(.system(size: 11)).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
            }
            if request.status == "pending" {
                WrapLayout {
                    Button("Run command", action: onApprove).buttonStyle(PrimaryButtonStyle(compact: true))
                    Button("Deny", action: onDeny).buttonStyle(SecondaryButtonStyle())
                }
            }
            if request.status == "done", let output = request.output {
                Button { showOutput.toggle() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: showOutput ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .semibold))
                        Text("Output")
                    }
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                }.buttonStyle(.plain)
                if showOutput {
                    ScrollView {
                        Text(output.isEmpty ? "(no output)" : output)
                            .font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 220).padding(10)
                    .background(Color.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.5))
    }

    private var title: String {
        switch request.status {
        case "pending": "Run this command?"
        case "running": "Running…"
        case "denied": "Not run: you denied it"
        case "expired": "Not run: this request is out of date"
        default:
            request.timedOut == true ? "Stopped after \(Int(ChatShellRunner.timeout)) seconds" : (request.exitCode == 0 ? "Ran successfully" : "Finished with exit code \(request.exitCode ?? -1)")
        }
    }
}

/// A file sent with a message: an image shows as a small thumbnail, anything else as a quiet name chip. A click opens it full size.
private struct SentAttachment: View {
    let name: String
    let url: URL
    @State private var image: NSImage?
    @State private var hovering = false

    private var exists: Bool { FileManager.default.fileExists(atPath: url.path) }
    private var shownName: String { name.hasPrefix("Pasted image ") ? "Clipboard image" : name }

    var body: some View {
        Button { AttachmentPreviewController.shared.show(url) } label: {
            Group {
                if let image {
                    Image(nsImage: image).resizable().scaledToFill()
                        .frame(width: 88, height: 60).clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                } else {
                    HStack(spacing: 6) {
                        Image(systemName: "doc").font(.system(size: 11))
                        Text(shownName).font(.system(size: 12)).lineLimit(1).truncationMode(.middle).frame(maxWidth: 160, alignment: .leading)
                    }
                    .foregroundStyle(.secondary).padding(.horizontal, 9).padding(.vertical, 6)
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.primary.opacity(hovering ? 0.22 : 0.1), lineWidth: 0.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(exists ? "\(shownName) · open full size" : "\(shownName) is no longer on disk")
        .disabled(!exists)
        .opacity(exists ? 1 : 0.5)
        .task(id: url) {
            guard ["png", "jpg", "jpeg", "webp", "gif"].contains(url.pathExtension.lowercased()) else { return }
            image = await Task.detached { NSImage(contentsOf: url) }.value
        }
    }
}

private struct ChatResponseView: View {
    let message: LocalChatMessage
    let running: Bool
    let engineName: String
    var onApproveShell: () -> Void = {}
    var onDenyShell: () -> Void = {}
    var onMemoryToggle: (UUID) -> Void = { _ in }
    @State private var details = false
    @State private var copied = false
    @State private var hovering = false

    /// "9s", "1m 28s".
    static func duration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        return total < 60 ? "\(total)s" : "\(total / 60)m \(total % 60)s"
    }

    /// "950", "4.6k", "12k", "1.2M".
    static func compact(_ count: Int) -> String {
        switch count {
        case ..<1000: return "\(count)"
        case ..<10_000: return String(format: "%.1fk", Double(count) / 1000)
        case ..<1_000_000: return "\(count / 1000)k"
        default: return String(format: "%.1fM", Double(count) / 1_000_000)
        }
    }

    private func attachmentURL(at index: Int, name: String) -> URL {
        if let paths = message.attachmentPaths, paths.indices.contains(index) {
            return URL(fileURLWithPath: paths[index])
        }
        return ChatConfiguration.directory.appendingPathComponent("Attachments").appendingPathComponent(name)
    }

    /// What the header names while the reply runs: the file being written, else the latest step.
    private var currentStep: String {
        if let file = message.buildFiles?.last { return "Writing \(file.name)" }
        return message.activity?.last(where: { !ChatActivityLog.isBookkeeping($0) })?.title ?? "Thinking…"
    }

    var body: some View {
        content
            .onAppear { if running { details = true } }
            .onChangeCompat(of: running) { if !$0 { details = false } }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 20) {
            if message.isUser, message.text.hasPrefix(AppTestReport.followUpPrefix) {
                TestFollowUpCard(text: message.text)
            } else if message.isUser, message.text.hasPrefix(ChatToolCall.followUpPrefix) || message.text.hasPrefix(ChatToolCall.ranPrefix) {
                AutomaticResultCard(text: message.text, images: (message.attachments ?? []).indices.map { attachmentURL(at: $0, name: message.attachments![$0]) })
            } else if message.isUser {
                HStack {
                    Spacer(minLength: 60)
                    VStack(alignment: .leading, spacing: 10) {
                        Text(message.text.components(separatedBy: "\n\nAttached file:").first ?? message.text)
                            .textSelection(.enabled).font(.system(size: 15))
                        if let files = message.attachments, !files.isEmpty {
                            WrapLayout {
                                ForEach(Array(files.enumerated()), id: \.offset) { index, name in
                                    SentAttachment(name: name, url: attachmentURL(at: index, name: name))
                                }
                            }
                        }
                    }.padding(16).background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 18))
                }
            } else {
                if let start = message.startedAt {
                    VStack(alignment: .leading, spacing: 10) {
                        TimelineView(.animation(minimumInterval: 1, paused: !running)) { context in
                            let end = message.finishedAt ?? (running ? context.date : start)
                            Button { details.toggle() } label: {
                                HStack(spacing: 8) {
                                    if running { OrcLoader(size: 16) }
                                    Text("\(running ? "Working" : "Worked") for \(Self.duration(end.timeIntervalSince(start)))")
                                    if running && !details {
                                        Text("· \(currentStep)").lineLimit(1)
                                    }
                                    if !running, let tokens = ChatActivityLog.totalTokens(message.activity ?? []) {
                                        Text("· \(Self.compact(tokens)) tokens").foregroundStyle(.tertiary)
                                    }
                                    Image(systemName: details ? "chevron.down" : "chevron.right").font(.system(size: 11))
                                    Spacer(minLength: 0)
                                }
                                .font(.system(size: 14)).foregroundStyle(.secondary)
                                // The whole row opens the steps, not only the words.
                                .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                                .contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                        if details {
                            ChatActivityLog(steps: message.activity ?? [], running: running, engineName: engineName,
                                            model: message.model, files: running ? message.buildFiles ?? [] : [])
                        }
                    }
                }
                if message.text.isEmpty {
                    // The header above already shows the loader and the current step; only a reply without one needs its own.
                    if message.startedAt == nil {
                        HStack(spacing: 8) { OrcLoader(size: 16); Text("Thinking…").foregroundStyle(.secondary) }
                    }
                } else {
                    ChatMarkdown(text: message.text)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let files = message.attachments, !files.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(Array(files.enumerated()), id: \.offset) { index, name in
                            GeneratedImage(url: attachmentURL(at: index, name: name))
                        }
                    }
                }
                if let changes = message.memoryChanges, !changes.isEmpty {
                    ChatMemoryChangesView(changes: changes, onToggle: onMemoryToggle)
                }
                if let call = message.toolCall {
                    ToolCallCard(call: call)
                }
                if let request = message.shell {
                    ShellRequestCard(request: request, onApprove: onApproveShell, onDeny: onDenyShell)
                }
                if let appID = message.createdAppID {
                    OpenAppPill(appID: appID)
                }
                if !running, !message.text.isEmpty {
                    HStack(spacing: 10) {
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(message.text, forType: .string)
                            copied = true
                        } label: { Image(systemName: copied ? "checkmark" : "square.on.square") }.help("Copy response")
                        if let time = message.finishedAt ?? message.startedAt {
                            Text(time, format: .dateTime.hour().minute())
                                .font(.system(size: 12)).foregroundStyle(.tertiary)
                                .help(time.formatted(date: .abbreviated, time: .standard))
                        }
                    }
                    .buttonStyle(ChromeButtonStyle()).font(.system(size: 15)).foregroundStyle(.secondary)
                    // Shown only while the pointer is over the reply; the row keeps its space so nothing jumps.
                    .opacity(hovering || copied ? 1 : 0)
                    .allowsHitTesting(hovering)
                }
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

/// The steps of one reply, shown the way Claude Code lists them: a coloured mark and a bright verb per step,
/// the target or output in a mono block under it, and a footer with the model and token count.
private struct ChatActivityLog: View {
    let steps: [ChatActivity]
    let running: Bool
    let engineName: String
    var model: String?
    /// The app files being written, listed after the steps so all progress sits in one place.
    var files: [ChatBuildFile] = []
    @State private var expanded: Set<String> = []

    /// Session start and turn end are bookkeeping, not work; they feed the footer instead of the list.
    static func isBookkeeping(_ step: ChatActivity) -> Bool {
        step.kind == "log" && ["Session started", "Turn finished", "Model is working"].contains(step.title)
    }

    static func totalTokens(_ steps: [ChatActivity]) -> Int? {
        guard let detail = steps.last(where: { $0.title == "Turn finished" })?.detail,
              let regex = try? NSRegularExpression(pattern: "input (\\d+), output (\\d+)"),
              let match = regex.firstMatch(in: detail, range: NSRange(detail.startIndex..., in: detail)),
              let input = Range(match.range(at: 1), in: detail).flatMap({ Int(detail[$0]) }),
              let output = Range(match.range(at: 2), in: detail).flatMap({ Int(detail[$0]) }) else { return nil }
        return input + output
    }

    private func style(_ kind: String) -> (icon: String, color: Color) {
        switch kind {
        case "thinking": ("brain", Color(red: 0.75, green: 0.62, blue: 0.95))
        case "command": ("terminal", Color(red: 0.55, green: 0.82, blue: 0.6))
        case "files": ("doc.text", Color(red: 0.5, green: 0.72, blue: 0.98))
        case "tool": ("wrench.and.screwdriver", Color(red: 0.95, green: 0.72, blue: 0.4))
        case "search": ("magnifyingglass", Color(red: 0.5, green: 0.85, blue: 0.85))
        case "plan": ("checklist", Color(red: 0.95, green: 0.7, blue: 0.55))
        case "message": ("text.bubble", Color.secondary)
        case "error": ("exclamationmark.triangle.fill", WorkspaceChrome.destructiveColor)
        default: ("circle.fill", Color.secondary)
        }
    }

    /// The text being written is already shown as the reply under the steps, so its live copy is left out of the list.
    private var work: [ChatActivity] { steps.filter { !Self.isBookkeeping($0) && !($0.kind == "message" && $0.title == "Writing") } }

    var body: some View {
        if work.isEmpty && !running {
            Text("No steps were reported.").font(.system(size: 12)).foregroundStyle(.secondary)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(work) { step in row(step) }
                        ForEach(files) { file in BuildFileRow(file: file) }
                        // The header carries the one loader; this line only says how long the model has been quiet.
                        if running && files.isEmpty {
                            TimelineView(.periodic(from: .now, by: 1)) { context in
                                let last = steps.last?.at
                                let quiet = engineName.lowercased().contains("codex") ? "Codex is reasoning and shows its steps only when each one finishes. It is still working" : "Waiting for the model"
                                Text(last.map { "\(quiet)… \(max(0, Int(context.date.timeIntervalSince($0))))s since the last update" } ?? "Starting \(engineName)…")
                                    .font(.system(size: 12)).foregroundStyle(.tertiary).padding(.leading, 24)
                            }
                        }
                        Color.clear.frame(height: 0).id("live")
                        footer
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                }
                .frame(maxHeight: 300)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
                .onChangeCompat(of: steps.count + files.count) { _ in proxy.scrollTo(running ? "live" : work.last?.id, anchor: .bottom) }
            }
        }
    }

    /// A step is one line: the verb and, after it, the first line of its target or output. Details open on a click.
    private func row(_ step: ChatActivity) -> some View {
        let look = style(step.kind)
        let detail = step.detail?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let open = expanded.contains(step.id)
        let summary = detail.split(separator: "\n").first.map(String.init) ?? ""
        let more = detail.contains("\n") || detail.count > 60
        return VStack(alignment: .leading, spacing: 5) {
            Button { if open { expanded.remove(step.id) } else { expanded.insert(step.id) } } label: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: look.icon).font(.system(size: 11, weight: .semibold)).foregroundStyle(look.color).frame(width: 16)
                        .opacity(step.running && running ? 0.55 : 1)
                    Text(step.title).font(.system(size: 13, weight: .medium))
                        .foregroundStyle(step.kind == "error" ? WorkspaceChrome.destructiveColor : Color.primary)
                    if !open, !summary.isEmpty {
                        Text(summary).font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    Spacer(minLength: 0)
                    if more {
                        Image(systemName: open ? "chevron.up" : "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(!more).help(more ? (open ? "Collapse" : "Show all") : "")
            if open, !detail.isEmpty {
                Text(detail).font(.system(size: 12, design: .monospaced)).foregroundStyle(Color.primary.opacity(0.72))
                    .lineLimit(60).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .background(Color.black.opacity(0.22), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .padding(.leading, 24)
            }
        }
        .id(step.id)
    }

    @ViewBuilder private var footer: some View {
        let parts = [model ?? engineName,
                     Self.totalTokens(steps).map { ChatResponseView.compact($0) + " tokens" }].compactMap { $0 }
        if !running {
            Text(parts.joined(separator: " · ")).font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }
}

/// Block layout preserves Markdown lists and code instead of flattening the response into one label.
private struct ChatMarkdown: View {
    let text: String
    private var blocks: [String] {
        var result: [String] = []
        var buffer: [String] = []
        var fenced = false
        for line in text.components(separatedBy: "\n") {
            if line.hasPrefix("```") {
                if !fenced, !buffer.isEmpty { result.append(buffer.joined(separator: "\n")); buffer = [] }
                buffer.append(line)
                fenced.toggle()
                if !fenced { result.append(buffer.joined(separator: "\n")); buffer = [] }
            } else if line.isEmpty && !fenced {
                if !buffer.isEmpty { result.append(buffer.joined(separator: "\n")); buffer = [] }
            } else { buffer.append(line) }
        }
        if !buffer.isEmpty { result.append(buffer.joined(separator: "\n")) }
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                if block.hasPrefix("```") {
                    let lines = block.components(separatedBy: "\n")
                    ScrollView(.horizontal) {
                        Text(lines.dropFirst().filter { $0 != "```" }.joined(separator: "\n"))
                            .font(.system(size: 11.5, design: .monospaced)).textSelection(.enabled).padding(14)
                    }.background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(block.components(separatedBy: "\n").enumerated()), id: \.offset) { _, line in
                            markdownLine(line)
                        }
                    }
                }
            }
        }.font(.system(size: 13.5)).lineSpacing(4).foregroundStyle(Color.primary.opacity(0.86)).textSelection(.enabled)
    }

    @ViewBuilder private func markdownLine(_ line: String) -> some View {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
            HStack(alignment: .top, spacing: 12) {
                Text("•").padding(.leading, 10)
                inline(String(trimmed.dropFirst(2)))
            }
        } else if trimmed.hasPrefix("#") {
            let title = trimmed.drop(while: { $0 == "#" || $0 == " " })
            inline(String(title)).font(.system(size: trimmed.hasPrefix("##") ? 15.5 : 19, weight: .semibold))
        } else {
            inline(line)
        }
    }

    private func inline(_ text: String) -> Text {
        Text((try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text))
    }
}


@MainActor
private final class ChatSpeechPlayback: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    @Published private(set) var speaking = false
    private let synthesizer = AVSpeechSynthesizer()

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func toggle(_ text: String) {
        if synthesizer.isSpeaking { stop() }
        else {
            speaking = true
            synthesizer.speak(AVSpeechUtterance(string: text))
        }
    }

    func stop() {
        synthesizer.stopSpeaking(at: .immediate)
        speaking = false
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in self?.speaking = false }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in self?.speaking = false }
    }
}


/// Test failures Orc sent back to the chat on its own: a short line, with the full report on demand.
private struct TestFollowUpCard: View {
    let text: String
    @State private var open = false

    private var headline: String {
        let first = text.split(separator: "\n").first.map(String.init) ?? text
        return first.replacingOccurrences(of: AppTestReport.followUpPrefix, with: "Tests for ")
    }

    /// Only the results: what the user wants to see. The instructions Orc gave the chat stay out of sight.
    private var results: String {
        guard let start = text.range(of: "All results:\n") else { return "" }
        let rest = text[start.upperBound...]
        return String(rest.range(of: "\n\n").map { rest[..<$0.lowerBound] } ?? rest)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { open.toggle() } label: {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.seal").foregroundStyle(.orange)
                    Text(headline + " Sent back to fix.").lineLimit(2)
                    Image(systemName: open ? "chevron.down" : "chevron.right").font(.system(size: 11))
                    Spacer(minLength: 0)
                }
                .font(.system(size: 13)).foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open, !results.isEmpty {
                Text(results).font(.system(size: 12.5)).foregroundStyle(.secondary).textSelection(.enabled)
                    .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
            }
        }
    }
}


/// A tool result or command output Orc sent the chat on its own: one quiet line, the output and screenshots on demand.
private struct AutomaticResultCard: View {
    let text: String
    let images: [URL]
    @State private var open = false

    private var firstLine: String { text.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? text }

    private var headline: String {
        var line = firstLine
        if line.hasPrefix(ChatToolCall.followUpPrefix) { line = String(line.dropFirst(ChatToolCall.followUpPrefix.count)) }
        if line.hasPrefix(ChatToolCall.ranPrefix) { line = "Ran " + line.dropFirst(ChatToolCall.ranPrefix.count) }
        if line.hasSuffix(":") { line.removeLast() }
        return line
    }

    private var failed: Bool { firstLine.hasSuffix("failed:") || text.contains("\nExit code ") && !text.contains("\nExit code 0.") }

    /// The body, with a script's JSON return value laid out readably.
    private var output: String {
        let parts = text.split(separator: "\n", maxSplits: 1)
        guard parts.count == 2 else { return "" }
        return String(parts[1]).split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            let prefix = "Script returned: "
            guard line.hasPrefix(prefix) else { return String(line) }
            let json = line.dropFirst(prefix.count)
            guard let object = try? JSONSerialization.jsonObject(with: Data(json.utf8), options: [.fragmentsAllowed]),
                  JSONSerialization.isValidJSONObject(object),
                  let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            else { return prefix + json.replacingOccurrences(of: "\\/", with: "/") }
            return "Script returned:\n" + String(decoding: data, as: UTF8.self)
        }
        .filter { $0 != "Screenshot attached." }
        .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { open.toggle() } label: {
                HStack(spacing: 8) {
                    Image(systemName: failed ? "exclamationmark.triangle" : (images.isEmpty ? "wrench.and.screwdriver" : "camera.viewfinder"))
                        .foregroundStyle(failed ? Color.orange : Color.secondary)
                    Text(headline).lineLimit(1).truncationMode(.middle)
                    Image(systemName: open ? "chevron.down" : "chevron.right").font(.system(size: 11))
                    Spacer(minLength: 0)
                }
                .font(.system(size: 13)).foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open {
                if !output.isEmpty {
                    ScrollView {
                        Text(output).font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 260)
                    .padding(12)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
                }
                ForEach(images, id: \.self) { url in
                    if let image = NSImage(contentsOf: url) {
                        Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                            .frame(maxWidth: 520, maxHeight: 340, alignment: .leading)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.1)))
                            .onTapGesture { AttachmentPreviewController.shared.show(url) }
                            .help("Open full size")
                    }
                }
            }
        }
    }
}


/// An image the chat generated, shown in full under its reply; click opens it large, drag it out or save a copy.
private struct GeneratedImage: View {
    let url: URL
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                    .frame(maxWidth: 480, maxHeight: 480, alignment: .leading)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
                    .onTapGesture { AttachmentPreviewController.shared.show(url) }
                    .onDrag { NSItemProvider(contentsOf: url) ?? NSItemProvider() }
                    .contextMenu {
                        Button("Open") { AttachmentPreviewController.shared.show(url) }
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                        Button("Copy Image") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.writeObjects([image])
                        }
                    }
                    .help("Click to open; drag it into an app or Finder")
            } else {
                Label(url.lastPathComponent, systemImage: "photo").font(.system(size: 12)).foregroundStyle(.secondary)
            }
        }
        .task(id: url) {
            image = NSImage(contentsOf: url)
        }
    }
}
