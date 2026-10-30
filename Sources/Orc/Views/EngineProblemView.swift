import AppKit
import SwiftUI

/// Says what is wrong with a Chat engine and the exact commands that fix it, with a way to check again or use the other engine.
struct EngineProblemView: View {
    let engine: WorkerKind
    let problem: ChatEngineProblem
    @ObservedObject private var health = ChatEngineHealth.shared
    @ObservedObject private var store = AppStore.shared
    @ObservedObject private var runs = ChatRunMonitor.shared

    private var alternative: WorkerKind? {
        WorkerKind.allCases.first { $0 != engine && health.isReady($0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(problem == .notInstalled ? "\(engine.chatName) is not installed" : "\(engine.chatName) is not signed in")
                    .font(.system(size: 13, weight: .semibold))
            }
            switch problem {
            case .notInstalled:
                step("1. Install it in Terminal", engine.installCommand)
                Text("No Node.js or curl? Try \(engine.installAlternative) instead.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                step("2. Then sign in", engine.loginCommand)
            case .signedOut:
                step("Sign in by running this in Terminal", engine.loginCommand)
            }
            HStack(spacing: 8) {
                Button("Open Terminal") {
                    NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"))
                }
                .buttonStyle(SecondaryButtonStyle())
                Button(health.checking ? "Checking…" : "Check again") { Task { await health.refresh() } }
                    .buttonStyle(SecondaryButtonStyle()).disabled(health.checking)
                if let alternative {
                    Button("Use \(alternative.chatName) instead") { store.setChatWorker(alternative) }
                        .buttonStyle(PrimaryButtonStyle(compact: true)).disabled(runs.busy)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.orange.opacity(0.35), lineWidth: 0.5))
    }

    private func step(_ title: String, _ command: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 12)).foregroundStyle(.secondary)
            CommandRow(command: command)
        }
    }
}

/// A command in monospace with a Copy button.
struct CommandRow: View {
    let command: String
    @State private var copied = false

    var body: some View {
        HStack(spacing: 8) {
            Text(command).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                .lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 4)
            Button(copied ? "Copied" : "Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
                copied = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
            }
            .buttonStyle(SubtleButtonStyle()).font(.system(size: 12))
        }
        .padding(.leading, 11).padding(.trailing, 4).padding(.vertical, 4)
        .background(Color.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}
