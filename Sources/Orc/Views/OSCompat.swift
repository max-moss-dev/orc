import SwiftUI

/// Thin wrappers so the app also runs on macOS 13 (Intel Macs that cannot install macOS 14).

struct CompatSettingsLink<Label: View>: View {
    @ViewBuilder var label: () -> Label

    var body: some View {
        if #available(macOS 14, *) {
            SettingsLink(label: label)
        } else {
            Button(action: { NSApp.sendAction(Selector(("showPreferencesWindow:")), to: nil, from: nil) }, label: label)
        }
    }
}

struct CompatEmptyState: View {
    let title: String
    let systemImage: String
    let description: String

    var body: some View {
        if #available(macOS 14, *) {
            ContentUnavailableView(title, systemImage: systemImage, description: Text(description))
        } else {
            VStack(spacing: 8) {
                Image(systemName: systemImage).font(.system(size: 34)).foregroundStyle(.secondary)
                Text(title).font(.title3.weight(.semibold))
                Text(description).foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, minHeight: 200)
        }
    }
}

extension View {
    /// `onChange` with the new value only; macOS 14 deprecated the one-parameter form this falls back to on 13.
    @ViewBuilder
    func onChangeCompat<Value: Equatable>(of value: Value, perform action: @escaping (Value) -> Void) -> some View {
        if #available(macOS 14, *) {
            onChange(of: value) { _, newValue in action(newValue) }
        } else {
            onChange(of: value, perform: action)
        }
    }

    @ViewBuilder
    func compatDefaultScrollAnchorBottom() -> some View {
        if #available(macOS 14, *) { defaultScrollAnchor(.bottom) } else { self }
    }
}
