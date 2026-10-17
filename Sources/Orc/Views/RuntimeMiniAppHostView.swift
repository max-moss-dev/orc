import SwiftUI

struct RuntimeMiniAppHostView: View {
    @ObservedObject var store: AppStore
    var miniApp: MiniAppDefinition
    @State private var values: [String: String] = [:]

    private var manifest: RuntimeMiniAppManifest? {
        miniApp.runtimeManifest
    }

    @ViewBuilder
    var body: some View {
        if let manifest {
            VStack(alignment: .leading, spacing: 12) {
                if !miniApp.details.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(miniApp.details)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                ForEach(manifest.blocks) { block in
                    blockView(block, depth: 0)
                }

                Spacer(minLength: 0)
            }
            .onAppear {
                values = store.loadRuntimeMiniAppState(for: miniApp)
            }
        } else {
            ContentUnavailableView(
                "Runtime App Unavailable",
                systemImage: "exclamationmark.triangle",
                description: Text("This runtime manifest could not be loaded.")
            )
        }
    }

    private func blockView(_ block: RuntimeMiniAppBlock, depth: Int) -> AnyView {
        switch block.type {
        case .stack:
            return stackView(for: block, depth: depth)
        case .group:
            return groupView(for: block, depth: depth)
        case .divider:
            return AnyView(Divider())
        case .text:
            return AnyView(
                Text(block.text.isEmpty ? block.title : block.text)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            )
        case .input:
            return AnyView(
                VStack(alignment: .leading, spacing: 6) {
                    if !block.title.isEmpty {
                        Text(block.title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    TextField(block.placeholder.isEmpty ? block.title : block.placeholder, text: binding(for: block.key))
                        .textFieldStyle(.roundedBorder)
                }
            )
        case .textarea:
            return AnyView(
                VStack(alignment: .leading, spacing: 6) {
                    if !block.title.isEmpty {
                        Text(block.title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    TextEditor(text: binding(for: block.key))
                        .font(.body)
                        .frame(minHeight: 160)
                        .padding(6)
                        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                    if !block.placeholder.isEmpty && (values[block.key] ?? "").isEmpty {
                        Text(block.placeholder)
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                }
            )
        case .button:
            return AnyView(
                Button(block.title.isEmpty ? "Run" : block.title) {
                    guard let action = block.action else { return }
                    store.performRuntimeMiniAppAction(action, for: miniApp, values: values)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            )
        }
    }

    private func stackView(for block: RuntimeMiniAppBlock, depth: Int) -> AnyView {
        if block.layout == .horizontal {
            return AnyView(
                HStack(alignment: .top, spacing: 12) {
                    ForEach(block.blocks) { child in
                        blockView(child, depth: depth + 1)
                    }
                }
            )
        } else {
            return AnyView(
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(block.blocks) { child in
                        blockView(child, depth: depth + 1)
                    }
                }
            )
        }
    }

    private func groupView(for block: RuntimeMiniAppBlock, depth: Int) -> AnyView {
        AnyView(
            VStack(alignment: .leading, spacing: 10) {
                if !block.title.isEmpty {
                    Text(block.title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }

                ForEach(block.blocks) { child in
                    blockView(child, depth: depth + 1)
                }
            }
            .padding(12)
            .background(Color.secondary.opacity(depth == 0 ? 0.08 : 0.05), in: RoundedRectangle(cornerRadius: 12))
        )
    }

    private func binding(for key: String) -> Binding<String> {
        Binding {
            values[key] ?? ""
        } set: { newValue in
            values[key] = newValue
            store.saveRuntimeMiniAppState(values, for: miniApp)
        }
    }
}
