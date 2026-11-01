import AppKit
import SwiftUI
import SwiftTerm

enum DockTab: String, CaseIterable, Identifiable {
    case logs, terminal
    var id: String { rawValue }
    var title: String { self == .logs ? "Logs" : "Terminal" }
}

/// The panel under the app: Logs and Terminal as tabs, resizable from its top edge.
struct BottomDock: View {
    @Binding var tab: DockTab
    @Binding var height: Double
    /// The most height the dock may take, so the app above keeps room.
    var maxHeight: CGFloat
    /// The selected app's log key and folder; nil for Orc itself.
    var appKey: String?
    var folder: String?
    var onClose: () -> Void

    @State private var dragStart: Double?

    var body: some View {
        VStack(spacing: 0) {
            Rectangle().fill(Color.primary.opacity(0.1)).frame(height: 1)
                .overlay(
                    Color.clear.frame(height: 9).contentShape(Rectangle())
                        .onHover { inside in if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() } }
                        .gesture(
                            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                                .onChanged { value in
                                    let start = dragStart ?? height
                                    dragStart = start
                                    height = min(max(start - value.translation.height, 120), Double(max(maxHeight, 160)))
                                }
                                .onEnded { _ in dragStart = nil }
                        )
                )
            HStack(spacing: 4) {
                ForEach(DockTab.allCases) { item in
                    Button { tab = item } label: {
                        Text(item.title).font(.system(size: 12, weight: tab == item ? .semibold : .regular))
                            .foregroundStyle(tab == item ? Color.primary : Color.secondary)
                            .padding(.horizontal, 10).frame(height: 24)
                            .background(Color.primary.opacity(tab == item ? 0.1 : 0), in: RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
                Button(action: onClose) { Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)) }
                    .buttonStyle(.plain).foregroundStyle(.secondary).frame(width: 24, height: 24).help("Close")
            }
            .padding(.horizontal, 8).padding(.vertical, 4)
            switch tab {
            case .logs: LogsPanel(appKey: appKey)
            case .terminal: TerminalPane(key: appKey, folder: folder)
            }
        }
        .frame(height: CGFloat(min(max(height, 120), Double(max(maxHeight, 160)))))
        .background(WorkspaceChrome.contentColor)
    }
}

/// Shows the shell of an app, with a restart button once it has exited.
struct TerminalPane: View {
    var key: String?
    var folder: String?

    var body: some View {
        TerminalPaneBody(session: TerminalSessions.session(key: key, folder: folder))
            .id(key ?? TerminalSessions.hostKey)
    }
}

private struct TerminalPaneBody: View {
    @ObservedObject var session: TerminalSession

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            TerminalHost(session: session)
                .padding(.leading, 8)
            if !session.running {
                HStack(spacing: 8) {
                    Text(session.exitStatus.map { "Shell exited with status \($0)" } ?? "Shell stopped").font(.system(size: 12)).foregroundStyle(.secondary)
                    Button("Restart") { session.restart() }
                }
                .padding(8).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8)).padding(10)
            }
        }
    }
}

private struct TerminalHost: NSViewRepresentable {
    let session: TerminalSession

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        attach(session.view, to: container)
        return container
    }

    func updateNSView(_ container: NSView, context: Context) {
        if session.view.superview !== container { attach(session.view, to: container) }
        DispatchQueue.main.async { [weak view = session.view] in
            guard let view, let window = view.window, window.firstResponder !== view else { return }
            window.makeFirstResponder(view)
        }
    }

    private func attach(_ view: NSView, to container: NSView) {
        container.subviews.forEach { $0.removeFromSuperview() }
        view.removeFromSuperview()
        view.frame = container.bounds
        view.autoresizingMask = [.width, .height]
        container.addSubview(view)
    }
}
