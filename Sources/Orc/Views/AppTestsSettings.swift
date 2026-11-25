import AppKit
import SwiftUI

/// The built-in checks every app gets, as Settings lists them.
enum BuiltInTestCatalog {
    static let checks: [(id: String, title: String, detail: String)] = [
        ("orc.js-syntax", "Scripts parse", "Every script file and inline script parses as a classic script (vendor/ and node_modules/ are skipped)."),
        ("orc.json", "JSON files read", "Every .json file is strict JSON (no trailing commas or comments)."),
        ("orc.files", "Linked files exist", "Every script, style, image and media file a page loads is in the app folder, and so are the entry and zone pages."),
        ("orc.typescript", "TypeScript compiles", "When the app has .ts files: tsc --noEmit (skipped when tsc is not installed)."),
        ("orc.backend-syntax", "Backend code parses", "When the app has a backend: node --check, bun or a Python parse of its entry."),
        ("orc.page-loads", "Page loads", "The app's page opens, finishes loading and shows something."),
        ("orc.page-errors", "No errors in the page", "The page logged no errors since the change."),
        ("orc.bridge", "Every page reaches Orc", "The main page and each zone page (the island page, for one) answer a real window.orc call, and every declared zone page is loaded."),
    ]
}

/// Settings → Tests: what Orc checks, the switches, and every app's last result.
struct TestsOverviewPage: View {
    @ObservedObject var store: AppStore
    @ObservedObject private var center = AppTestCenter.shared
    let apps: [MiniAppDefinition]
    let openApp: (MiniAppDefinition) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Tests").font(.system(size: 22, weight: .semibold, design: .rounded))
                Text("After each change the chat makes to an app, Orc runs these checks and the app's own tests. Failures go back to the chat to fix before the change counts as done.")
                    .font(.system(size: 13)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            card {
                Toggle(isOn: Binding(get: { store.settings.appTestsEnabled ?? true }, set: { store.setAppTestsEnabled($0) })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Test every change the chat makes").font(.system(size: 13, weight: .medium))
                        Text("Off: changes install without tests, and the chat gets no failures to fix.").font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.switch)
                Divider()
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Fix rounds per request").font(.system(size: 13, weight: .medium))
                        Text("How many times the chat may try to fix failing tests before Orc stops and asks you. Orc also stops when a fix leaves the same failures.")
                            .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 16)
                    Stepper(value: Binding(get: { store.settings.appTestFixRounds ?? AppTestReport.maxFixRounds }, set: { store.setAppTestFixRounds($0) }), in: 1...6) {
                        Text("\(store.settings.appTestFixRounds ?? AppTestReport.maxFixRounds)").monospacedDigit()
                    }
                    .fixedSize()
                }
            }
            section("Checks on every app") {
                card {
                    ForEach(Array(BuiltInTestCatalog.checks.enumerated()), id: \.offset) { index, check in
                        if index > 0 { Divider() }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(check.title).font(.system(size: 13, weight: .medium))
                            Text(check.detail).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            section("Apps") {
                card {
                    if apps.isEmpty { Text("No apps with files yet.").font(.system(size: 13)).foregroundStyle(.secondary) }
                    ForEach(Array(apps.enumerated()), id: \.element.id) { index, app in
                        if index > 0 { Divider() }
                        HStack(spacing: 10) {
                            AppIconImage(name: app.icon.isEmpty ? "app.dashed" : app.icon).frame(width: 18).foregroundStyle(.secondary)
                            Button { openApp(app) } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(app.name).font(.system(size: 13, weight: .medium))
                                    Text(statusLine(app)).font(.system(size: 12)).foregroundStyle(statusColor(app))
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            Spacer(minLength: 8)
                            RunTestsButton(app: app)
                        }
                    }
                }
            }
        }
    }

    private func statusLine(_ app: MiniAppDefinition) -> String {
        let declared = app.runtimeWebManifest?.tests?.count ?? 0
        let own = declared == 0 ? "no tests of its own" : "\(declared) test\(declared == 1 ? "" : "s") of its own"
        if center.running.contains(app.id) { return "Running… · \(own)" }
        guard let report = center.report(for: app) else { return "Not run yet · \(own)" }
        return "\(report.headline) · \(own) · \(report.ranAt.formatted(.relative(presentation: .named)))"
    }

    private func statusColor(_ app: MiniAppDefinition) -> Color {
        guard let report = center.reports[app.id] ?? center.report(for: app) else { return .secondary }
        return report.failed.isEmpty ? .secondary : .orange
    }
}

/// Settings → Tests → one app: its tests and checks with the last result, screenshots, and a Run button.
struct AppTestsPage: View {
    let app: MiniAppDefinition
    @ObservedObject private var center = AppTestCenter.shared
    @State private var openScripts: Set<String> = []

    var body: some View {
        let report = center.reports[app.id] ?? center.report(for: app)
        let results = Dictionary(report?.results.map { ($0.id, $0) } ?? [], uniquingKeysWith: { first, _ in first })
        let declared = app.runtimeWebManifest?.tests ?? []
        VStack(alignment: .leading, spacing: 22) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(app.name).font(.system(size: 22, weight: .semibold, design: .rounded))
                    Text(report.map { "Last run \($0.ranAt.formatted(.relative(presentation: .named))): \($0.headline)." } ?? "Not run yet.")
                        .font(.system(size: 13)).foregroundStyle(report?.failed.isEmpty == false ? .orange : .secondary)
                }
                Spacer()
                RunTestsButton(app: app)
            }
            section("The app's tests") {
                card {
                    if declared.isEmpty {
                        Text("None yet. Ask the app's chat to add tests (for example \"add a test that the caret is white\"); the chat also adds them when it builds features or fixes bugs.")
                            .font(.system(size: 13)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(Array(declared.enumerated()), id: \.element.id) { index, test in
                        if index > 0 { Divider() }
                        testRow(id: test.id, title: test.title, kind: test.kind.rawValue, result: results[test.id], script: [test.setup.map { "// setup\n" + $0 }, test.script].compactMap { $0 }.joined(separator: "\n\n"), expect: test.expect)
                    }
                }
            }
            section("Checks on every app") {
                card {
                    ForEach(Array(BuiltInTestCatalog.checks.enumerated()), id: \.offset) { index, check in
                        if index > 0 { Divider() }
                        testRow(id: check.id, title: check.title, kind: "builtin", result: results[check.id], script: nil, expect: nil)
                    }
                }
            }
        }
    }

    @ViewBuilder private func testRow(id: String, title: String, kind: String, result: AppTestResult?, script: String?, expect: String?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                statusIcon(result?.status)
                Text(title).font(.system(size: 13, weight: .medium))
                if kind != "builtin" { Text(kind).font(.system(size: 11)).foregroundStyle(.tertiary) }
                Spacer(minLength: 8)
                if let script, !script.isEmpty {
                    Button(openScripts.contains(id) ? "Hide script" : "Script") {
                        if openScripts.contains(id) { openScripts.remove(id) } else { openScripts.insert(id) }
                    }
                    .buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
            if let expect { Text("Should show: \(expect)").font(.system(size: 12)).foregroundStyle(.secondary) }
            if let message = result?.message, result?.status != .pass || kind == "builtin" {
                Text(message).font(.system(size: 12, design: result?.status == .fail ? .monospaced : .default))
                    .foregroundStyle(result?.status == .fail ? .orange : .secondary).textSelection(.enabled).lineLimit(8)
            }
            if let path = result?.screenshot, let image = NSImage(contentsOfFile: path) {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fit).frame(maxWidth: 420, maxHeight: 220, alignment: .leading)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.1)))
                    .onTapGesture { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
                    .help("Open the screenshot")
            }
            if let script, openScripts.contains(id) {
                Text(script).font(.system(size: 11.5, design: .monospaced)).textSelection(.enabled)
                    .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    @ViewBuilder private func statusIcon(_ status: AppTestResult.Status?) -> some View {
        switch status {
        case .pass?: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .fail?: Image(systemName: "xmark.circle.fill").foregroundStyle(.orange)
        case .review?: Image(systemName: "eye.circle.fill").foregroundStyle(.blue)
        case .skip?: Image(systemName: "minus.circle").foregroundStyle(.secondary)
        case nil: Image(systemName: "circle").foregroundStyle(.tertiary)
        }
    }
}

struct RunTestsButton: View {
    let app: MiniAppDefinition
    @ObservedObject private var center = AppTestCenter.shared

    var body: some View {
        if center.running.contains(app.id) {
            HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Running…").font(.system(size: 12)).foregroundStyle(.secondary) }
        } else {
            Button("Run Tests") { center.runByHand(app) }
                .disabled(center.fixing.contains(app.id))
                .help(center.fixing.contains(app.id) ? "The chat is fixing this app's tests" : "Run the checks and the app's tests in its open page")
        }
    }
}

private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
    VStack(alignment: .leading, spacing: 8) {
        Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
        content()
    }
}

private func card<Content: View>(@ViewBuilder content: () -> Content) -> some View {
    VStack(alignment: .leading, spacing: 12) { content() }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
}
