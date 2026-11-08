import AppKit
import JavaScriptCore
import WebKit

/// Runs an app's tests: Orc's built-in checks that every app gets (code that parses, files that exist, a page that loads
/// without errors), then the tests the app declares in its manifest, in the app's live page.
/// What Settings and the app's tab show about tests: runs in progress, fix rounds the chat is working on, the last reports.
@MainActor
final class AppTestCenter: ObservableObject {
    static let shared = AppTestCenter()

    @Published private(set) var running: Set<UUID> = []
    /// Apps whose chat is fixing failed tests; the change is not finished until they pass or the rounds run out.
    @Published private(set) var fixing: Set<UUID> = []
    @Published private(set) var reports: [UUID: AppTestReport] = [:]

    private init() {}

    func isBusy(_ appID: UUID) -> Bool { running.contains(appID) || fixing.contains(appID) }
    func setRunning(_ appID: UUID, _ value: Bool) { if value { running.insert(appID) } else { running.remove(appID) } }
    func setFixing(_ appID: UUID, _ value: Bool) { if value { fixing.insert(appID) } else { fixing.remove(appID) } }
    func store(_ report: AppTestReport) { reports[report.appID] = report }

    /// The last report, read from disk the first time (it survives a restart).
    func report(for app: MiniAppDefinition) -> AppTestReport? {
        if let report = reports[app.id] { return report }
        guard let folder = app.runtimeFolderPath else { return nil }
        let url = AppStore.shared.testResultsRootURL.appendingPathComponent(URL(fileURLWithPath: folder).lastPathComponent)
            .appendingPathComponent("report.json")
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: url), let report = try? decoder.decode(AppTestReport.self, from: data),
              report.appID == app.id else { return nil }
        DispatchQueue.main.async { self.reports[app.id] = report }
        return report
    }

    /// Runs the app's tests by hand (Settings, the tab menu) and posts the outcome as a notice.
    func runByHand(_ app: MiniAppDefinition) {
        guard !running.contains(app.id) else { return }
        Task { @MainActor in
            guard let report = await AppTestRunner.run(app, since: Date().addingTimeInterval(-60)) else { return }
            let failed = report.failed.map(\.title).prefix(3).joined(separator: ", ")
            AppNotices.shared.post(title: "\(app.name): \(report.failed.isEmpty ? "tests passed" : "tests failed")",
                                   body: report.headline + (failed.isEmpty ? "" : ". " + failed), appID: app.id, appName: app.name)
        }
    }
}

@MainActor
enum AppTestRunner {
    static func isRunning(_ appID: UUID) -> Bool { AppTestCenter.shared.running.contains(appID) }

    /// Runs everything and saves the report next to the screenshots. `since` is when the app last changed: page errors
    /// logged before it belong to the old version.
    static func run(_ app: MiniAppDefinition, since: Date = Date()) async -> AppTestReport? {
        let center = AppTestCenter.shared
        guard let folderPath = app.runtimeFolderPath, !center.running.contains(app.id) else { return nil }
        center.setRunning(app.id, true)
        defer { center.setRunning(app.id, false) }
        let folder = URL(fileURLWithPath: folderPath, isDirectory: true)
        let manifest = app.runtimeWebManifest
        let output = AppStore.shared.testResultsRootURL.appendingPathComponent(folder.lastPathComponent, isDirectory: true)
        // Screenshots of the last run go; the new run writes its own.
        for old in (try? FileManager.default.contentsOfDirectory(at: output, includingPropertiesForKeys: nil)) ?? [] where old.pathExtension == "png" {
            try? FileManager.default.removeItem(at: old)
        }
        try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

        var results = await Task.detached(priority: .userInitiated) { staticChecks(folder: folder, manifest: manifest) }.value
        results += await toolChecks(folder: folder, manifest: manifest)
        results += await pageTests(app, tests: manifest?.tests ?? [], since: since, output: output)

        let report = AppTestReport(appID: app.id, appName: app.name, ranAt: Date(), results: results)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try? encoder.encode(report).write(to: output.appendingPathComponent("report.json"), options: .atomic)
        center.store(report)
        let failed = report.failed.map(\.id).joined(separator: ", ")
        if report.failed.isEmpty { AppLog.info("Tests: \(report.headline)", source: "host", app: app.logKey) }
        else { AppLog.error("Tests: \(report.headline) (\(failed))", source: "host", app: app.logKey) }
        return report
    }

    // MARK: Built-in checks on the files

    /// Folders that hold code the app did not write.
    private nonisolated static let skippedFolders: Set<String> = ["node_modules", "vendor", ".git", "dist", "build"]

    nonisolated static func appFiles(in folder: URL) -> [String] {
        let root = folder.resolvingSymlinksInPath().path
        let enumerator = FileManager.default.enumerator(at: folder.resolvingSymlinksInPath(), includingPropertiesForKeys: [.isDirectoryKey],
                                                        options: [.skipsHiddenFiles])
        var files: [String] = []
        while let url = enumerator?.nextObject() as? URL {
            if skippedFolders.contains(url.lastPathComponent), (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                enumerator?.skipDescendants()
                continue
            }
            let path = url.resolvingSymlinksInPath().path
            guard path.hasPrefix(root + "/"), (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true else { continue }
            files.append(String(path.dropFirst(root.count + 1)))
        }
        return files.sorted()
    }

    /// Checks that need nothing but the files: every script parses, every JSON file reads, every page's local links exist.
    nonisolated static func staticChecks(folder: URL, manifest: RuntimeWebAppManifest?) -> [AppTestResult] {
        let files = appFiles(in: folder)
        func read(_ name: String) -> String? { try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8) }
        var results: [AppTestResult] = []

        // Scripts: parsed as classic scripts, the way the page loads them.
        let pages = files.filter { $0.hasSuffix(".html") }
        let pageText = pages.compactMap(read).joined(separator: "\n")
        let backendFiles = Set(manifest?.backend.map { [$0.entry] } ?? [])
        var syntaxErrors: [String] = []
        var scriptCount = 0
        let context = JSContext()
        for name in files where name.hasSuffix(".js") && !backendFiles.contains(name) {
            guard let source = read(name) else { continue }
            scriptCount += 1
            context?.setObject(source, forKeyedSubscript: "__source" as NSString)
            let error = context?.evaluateScript("(function () { try { new Function(__source); return null } catch (e) { return String(e) } })()")?.toString()
            guard let error, error != "null", error != "undefined" else { continue }
            // A file no page loads may be an ES module of the backend; it is the backend check's business.
            let loaded = pageText.contains((name as NSString).lastPathComponent)
            if !loaded, error.contains("import") || error.contains("export") { continue }
            syntaxErrors.append("\(name): \(error)")
        }
        // Inline scripts in the pages, without a src.
        for page in pages {
            guard let html = read(page) else { continue }
            for (index, script) in inlineScripts(in: html).enumerated() {
                scriptCount += 1
                context?.setObject(script, forKeyedSubscript: "__source" as NSString)
                let error = context?.evaluateScript("(function () { try { new Function(__source); return null } catch (e) { return String(e) } })()")?.toString()
                if let error, error != "null", error != "undefined" { syntaxErrors.append("\(page) inline script \(index + 1): \(error)") }
            }
        }
        results.append(AppTestResult(id: "orc.js-syntax", title: "Scripts parse", kind: "builtin",
                                     status: syntaxErrors.isEmpty ? .pass : .fail,
                                     message: syntaxErrors.isEmpty ? "\(scriptCount) scripts" : syntaxErrors.joined(separator: "\n")))

        var jsonErrors: [String] = []
        for name in files where name.hasSuffix(".json") {
            // JSON.parse is strict (no trailing commas or comments), like the browser and Node reading the file.
            guard let source = read(name) else { continue }
            context?.setObject(source, forKeyedSubscript: "__source" as NSString)
            let error = context?.evaluateScript("(function () { try { JSON.parse(__source); return null } catch (e) { return String(e) } })()")?.toString()
            if let error, error != "null", error != "undefined" { jsonErrors.append("\(name): \(error)") }
        }
        results.append(AppTestResult(id: "orc.json", title: "JSON files read", kind: "builtin",
                                     status: jsonErrors.isEmpty ? .pass : .fail, message: jsonErrors.isEmpty ? nil : jsonErrors.joined(separator: "\n")))

        var missing: [String] = []
        for page in pages {
            guard let html = read(page) else { continue }
            let base = (page as NSString).deletingLastPathComponent
            for reference in localReferences(in: html) {
                let path = ((base as NSString).appendingPathComponent(reference) as NSString).standardizingPath
                if !FileManager.default.fileExists(atPath: folder.appendingPathComponent(path).path) { missing.append("\(page) loads \(reference)") }
            }
        }
        if manifest?.backend?.servesUI != true, !files.contains(manifest?.entry ?? "index.html") { missing.append("the entry page \(manifest?.entry ?? "index.html")") }
        for surface in manifest?.surfaces ?? [] {
            if let entry = surface.entry, !files.contains(entry) { missing.append("the \(surface.zone) page \(entry)") }
        }
        results.append(AppTestResult(id: "orc.files", title: "Linked files exist", kind: "builtin",
                                     status: missing.isEmpty ? .pass : .fail, message: missing.isEmpty ? nil : "Missing: " + missing.joined(separator: "\n")))
        return results
    }

    /// `src` and `href` values of a page that point at files of the app (not the web, not anchors).
    nonisolated static func localReferences(in html: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: #"<(?:script|link|img|source|audio|video)\b[^>]*?\s(?:src|href)\s*=\s*["']([^"']+)["']"#,
                                                   options: [.caseInsensitive]) else { return [] }
        let text = html as NSString
        return regex.matches(in: html, range: NSRange(location: 0, length: text.length)).compactMap { match in
            var value = text.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespaces)
            if let cut = value.firstIndex(where: { $0 == "?" || $0 == "#" }) { value = String(value[..<cut]) }
            let lower = value.lowercased()
            guard !value.isEmpty, !value.hasPrefix("/"), !lower.contains(":"), !value.contains("${") else { return nil }
            return value.removingPercentEncoding ?? value
        }
    }

    nonisolated static func inlineScripts(in html: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: #"<script\b([^>]*)>([\s\S]*?)</script>"#, options: [.caseInsensitive]) else { return [] }
        let text = html as NSString
        return regex.matches(in: html, range: NSRange(location: 0, length: text.length)).compactMap { match in
            let attributes = text.substring(with: match.range(at: 1)).lowercased()
            guard !attributes.contains("src="), !attributes.contains("module"), !attributes.contains("json"), !attributes.contains("text/template") else { return nil }
            let body = text.substring(with: match.range(at: 2))
            return body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : body
        }
    }

    // MARK: Checks with the developer tools on this Mac

    private static func quoted(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    /// TypeScript and the backend, checked with the tools the Mac has; skipped when it has none.
    private static func toolChecks(folder: URL, manifest: RuntimeWebAppManifest?) async -> [AppTestResult] {
        var results: [AppTestResult] = []
        let files = await Task.detached { appFiles(in: folder) }.value
        if files.contains(where: { $0.hasSuffix(".ts") || $0.hasSuffix(".tsx") }) {
            if let tsc = CLILocator.find("tsc") {
                let command = files.contains("tsconfig.json") ? "\(quoted(tsc)) --noEmit -p ." :
                    "\(quoted(tsc)) --noEmit --allowJs false --skipLibCheck --target es2020 --lib es2020,dom " + files.filter { $0.hasSuffix(".ts") || $0.hasSuffix(".tsx") }.map(quoted).joined(separator: " ")
                let result = await ChatShellRunner.run(command, in: folder, timeout: 90)
                results.append(AppTestResult(id: "orc.typescript", title: "TypeScript compiles", kind: "builtin",
                                             status: result.exitCode == 0 ? .pass : .fail, message: result.exitCode == 0 ? nil : ChatShellRunner.truncated(result.output, limit: 4000)))
            } else {
                results.append(AppTestResult(id: "orc.typescript", title: "TypeScript compiles", kind: "builtin", status: .skip, message: "tsc is not installed on this Mac"))
            }
        }
        if let backend = manifest?.backend, files.contains(backend.entry) {
            let entry = quoted(backend.entry)
            let check: (tool: String, command: (String) -> String)?
            switch backend.runtime {
            case "node": check = ("node", { "\(quoted($0)) --check \(entry)" })
            case "bun": check = ("bun", { "\(quoted($0)) build --no-bundle \(entry) > /dev/null" })
            case "python3": check = ("python3", { "\(quoted($0)) -c 'import ast,sys; ast.parse(open(sys.argv[1]).read(), sys.argv[1])' \(entry)" })
            default: check = nil
            }
            if let check, let tool = CLILocator.find(check.tool) {
                let result = await ChatShellRunner.run(check.command(tool), in: folder, timeout: 60)
                results.append(AppTestResult(id: "orc.backend-syntax", title: "Backend code parses", kind: "builtin",
                                             status: result.exitCode == 0 ? .pass : .fail, message: result.exitCode == 0 ? nil : ChatShellRunner.truncated(result.output, limit: 4000)))
            } else {
                results.append(AppTestResult(id: "orc.backend-syntax", title: "Backend code parses", kind: "builtin", status: .skip,
                                             message: "No \(backend.runtime) checker on this Mac"))
            }
        }
        return results
    }

    // MARK: The live page

    /// Helpers every dom and visual test script gets.
    static let prelude = #"""
    const assert = (condition, message) => { if (!condition) throw new Error(message || 'Assertion failed'); };
    const wait = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
    const $ = (selector) => document.querySelector(selector);
    const $$ = (selector) => Array.from(document.querySelectorAll(selector));
    const style = (target) => { const el = typeof target === 'string' ? document.querySelector(target) : target; if (!el) throw new Error('No element ' + target); return getComputedStyle(el); };
    const color = (value) => { const c = document.createElement('canvas').getContext('2d'); c.fillStyle = '#000'; c.fillStyle = value; const s = c.fillStyle; if (s[0] === '#') { return { r: parseInt(s.slice(1, 3), 16), g: parseInt(s.slice(3, 5), 16), b: parseInt(s.slice(5, 7), 16), a: 1 }; } const m = s.match(/[\d.]+/g) || [0, 0, 0, 1]; return { r: +m[0], g: +m[1], b: +m[2], a: m[3] === undefined ? 1 : +m[3] }; };
    const contrast = (a, b) => { const l = (x) => { const k = [x.r, x.g, x.b].map((v) => { v /= 255; return v <= 0.03928 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4); }); return 0.2126 * k[0] + 0.7152 * k[1] + 0.0722 * k[2]; }; const A = l(typeof a === 'string' ? color(a) : a), B = l(typeof b === 'string' ? color(b) : b); return (Math.max(A, B) + 0.05) / (Math.min(A, B) + 0.05); };
    """#

    /// Runs one script as an async function body with the helpers, with a time limit, and reads the verdict.
    private static func evaluate(_ script: String, in webView: WKWebView, timeout: Int = 10_000) async -> (ok: Bool, message: String?) {
        let body = """
        \(prelude)
        const run = async () => {
        \(script)
        };
        const limit = new Promise((_, reject) => setTimeout(() => reject(new Error('Timed out after \(timeout / 1000) s')), \(timeout)));
        let r;
        try { r = await Promise.race([run(), limit]); }
        catch (e) { return JSON.stringify({ ok: false, message: String(e && e.message || e) }); }
        if (r === undefined || r === true || r === null) return JSON.stringify({ ok: true });
        if (r === false) return JSON.stringify({ ok: false, message: 'The test returned false' });
        if (typeof r === 'object') return JSON.stringify({ ok: !!r.ok, message: r.message === undefined ? undefined : String(r.message) });
        return JSON.stringify({ ok: false, message: 'The test returned ' + String(r) + ' instead of true or {ok}' });
        """
        do {
            let raw = try await webView.callAsyncJavaScript(body, arguments: [:], in: nil, contentWorld: .page) as? String ?? ""
            let object = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any]
            return (object?["ok"] as? Bool ?? false, object?["message"] as? String)
        } catch {
            let info = (error as NSError).userInfo
            return (false, info["WKJavaScriptExceptionMessage"] as? String ?? error.localizedDescription)
        }
    }

    /// Waits for the app's page (opening its tab when it is not open), for it to finish loading, and for it to settle.
    private static func livePage(for app: MiniAppDefinition, timeout: TimeInterval = 25) async -> WKWebView? {
        if AppToolRunner.webView(for: app.id) == nil { AppStore.shared.requestedMiniAppID = app.id }
        // An install reloads the page a moment later; do not catch the old one.
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let webView = AppToolRunner.webView(for: app.id), webView.url != nil, !webView.isLoading {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                if let settled = AppToolRunner.webView(for: app.id), !settled.isLoading { return settled }
            }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        return nil
    }

    private static func pageTests(_ app: MiniAppDefinition, tests: [AppTestSpec], since: Date, output: URL) async -> [AppTestResult] {
        guard let webView = await livePage(for: app) else {
            return [AppTestResult(id: "orc.page-loads", title: "Page loads", kind: "builtin", status: .fail,
                                  message: "The app's page did not open and finish loading within 25 seconds")]
                + tests.map { AppTestResult(id: $0.id, title: $0.title, kind: $0.kind.rawValue, status: .skip, message: "The page did not load") }
        }
        var results: [AppTestResult] = []
        let ready = await evaluate("return document.readyState !== 'loading' && !!document.body && document.body.children.length > 0 ? true : { ok: false, message: 'The page body is empty' };", in: webView)
        results.append(AppTestResult(id: "orc.page-loads", title: "Page loads", kind: "builtin", status: ready.ok ? .pass : .fail, message: ready.message))

        var query = LogQuery()
        query.scope = .app(app.logKey)
        query.sources = ["page"]
        query.minLevel = .error
        query.since = since
        query.limit = 20
        let errors = LogStore.shared.entries(query).map(\.message)
        results.append(AppTestResult(id: "orc.page-errors", title: "No errors in the page", kind: "builtin",
                                     status: errors.isEmpty ? .pass : .fail, message: errors.isEmpty ? nil : errors.joined(separator: "\n")))

        // Every page of the app must reach Orc through window.orc: a page that only works with a stand-in for the bridge
        // passes its own tests and still fails for real (an island page loaded from an old backend port, for one).
        let zonePages = SurfacePages.pages(appID: app.id)
        let bridgeScript = "assert(window.orc && typeof window.orc.getCapabilities === 'function', 'window.orc is missing'); await window.orc.getCapabilities();"
        var bridgeFailures: [String] = []
        for (zone, page) in [(SurfaceZone.main, webView)] + zonePages.map({ ($0.zone, $0.webView) }) {
            let verdict = await evaluate(bridgeScript, in: page)
            if !verdict.ok { bridgeFailures.append("\(zone.rawValue) page: \(verdict.message ?? "no answer")") }
        }
        for surface in app.runtimeWebManifest?.surfaces ?? [] where surface.entry != nil && surface.zone != SurfaceZone.main.rawValue {
            if !zonePages.contains(where: { $0.zone.rawValue == surface.zone }) {
                bridgeFailures.append("\(surface.zone) page is not loaded (is the zone switched on in Settings?)")
            }
        }
        results.append(AppTestResult(id: "orc.bridge", title: "Every page reaches Orc", kind: "builtin",
                                     status: bridgeFailures.isEmpty ? .pass : .fail,
                                     message: bridgeFailures.isEmpty ? "\(1 + zonePages.count) page\(zonePages.isEmpty ? "" : "s")" : bridgeFailures.joined(separator: "\n")))

        for test in tests {
            // A test of another zone runs in that zone's page.
            let target: WKWebView
            if let zone = test.zone, zone != SurfaceZone.main.rawValue {
                guard let page = zonePages.first(where: { $0.zone.rawValue == zone })?.webView else {
                    results.append(AppTestResult(id: test.id, title: test.title, kind: test.kind.rawValue, status: .fail,
                                                 message: "The \(zone) page is not loaded", expect: test.expect))
                    continue
                }
                target = page
            } else {
                target = webView
            }
            let webView = target
            switch test.kind {
            case .dom:
                let verdict = await evaluate(test.script ?? "return true", in: webView)
                results.append(AppTestResult(id: test.id, title: test.title, kind: "dom", status: verdict.ok ? .pass : .fail, message: verdict.message))
            case .visual:
                if let setup = test.setup {
                    let prepared = await evaluate(setup, in: webView)
                    guard prepared.ok else {
                        results.append(AppTestResult(id: test.id, title: test.title, kind: "visual", status: .fail,
                                                     message: "Setup failed: \(prepared.message ?? "unknown error")", expect: test.expect))
                        continue
                    }
                }
                try? await Task.sleep(nanoseconds: 300_000_000)
                let shot = await screenshot(webView, selector: test.selector, to: output.appendingPathComponent("\(test.id).png"))
                if let script = test.script {
                    let verdict = await evaluate(script, in: webView)
                    results.append(AppTestResult(id: test.id, title: test.title, kind: "visual", status: verdict.ok ? .pass : .fail,
                                                 message: verdict.message, screenshot: shot?.path, expect: test.expect))
                } else {
                    results.append(AppTestResult(id: test.id, title: test.title, kind: "visual", status: shot == nil ? .fail : .review,
                                                 message: shot == nil ? "No screenshot (is the selector right and the element on screen?)" : nil,
                                                 screenshot: shot?.path, expect: test.expect))
                }
            }
        }
        return results
    }

    /// Chat tool `orc_screenshot`: opens the app, optionally runs a script in its live page (click, type, open a panel; the
    /// script's return value comes back as text), waits, and takes a screenshot of the page or of `selector`.
    static func inspect(_ app: MiniAppDefinition, script: String?, selector: String?, waitMs: Int) async -> (ok: Bool, text: String, screenshot: URL?) {
        guard let webView = await livePage(for: app) else {
            return (false, "The app's page did not open and finish loading within 25 seconds.", nil)
        }
        var text = ""
        if let script, !script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let body = """
            \(prelude)
            const run = async () => {
            \(script)
            };
            const limit = new Promise((_, reject) => setTimeout(() => reject(new Error('Timed out after 10 s')), 10000));
            try { const r = await Promise.race([run(), limit]); return JSON.stringify({ ok: true, value: r === undefined ? null : r }); }
            catch (e) { return JSON.stringify({ ok: false, message: String(e && e.message || e) }); }
            """
            do {
                let raw = try await webView.callAsyncJavaScript(body, arguments: [:], in: nil, contentWorld: .page) as? String ?? ""
                let object = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any]
                if object?["ok"] as? Bool == true {
                    if let value = object?["value"], !(value is NSNull) {
                        let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .withoutEscapingSlashes])
                        text = "Script returned: " + (data.map { String(decoding: $0, as: UTF8.self) } ?? "\(value)") + "\n"
                    } else { text = "Script ran.\n" }
                } else { text = "Script failed: \(object?["message"] as? String ?? "unknown error")\n" }
            } catch {
                let info = (error as NSError).userInfo
                text = "Script failed: \(info["WKJavaScriptExceptionMessage"] as? String ?? error.localizedDescription)\n"
            }
        }
        try? await Task.sleep(nanoseconds: UInt64(max(0, min(waitMs, 5000))) * 1_000_000 + 300_000_000)
        let folder = URL(fileURLWithPath: app.runtimeFolderPath ?? NSTemporaryDirectory()).lastPathComponent
        let output = AppStore.shared.testResultsRootURL.appendingPathComponent(folder, isDirectory: true).appendingPathComponent("chat", isDirectory: true)
        try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let shot = await screenshot(webView, selector: selector, to: output.appendingPathComponent("shot-\(Int(Date().timeIntervalSince1970)).png"))
        if shot == nil { text += "No screenshot" + (selector != nil ? " (is the selector right and the element on screen?)" : "") + ".\n" }
        else { text += "Screenshot attached.\n" }
        return (shot != nil || !text.contains("failed"), text, shot)
    }

    /// A PNG of the page, or of one element of it.
    private static func screenshot(_ webView: WKWebView, selector: String?, to url: URL) async -> URL? {
        let configuration = WKSnapshotConfiguration()
        if let selector {
            let encoded = (try? JSONSerialization.data(withJSONObject: [selector], options: [])).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
            let rectScript = "const el = document.querySelector(\(encoded)[0]); if (!el) return null; el.scrollIntoView({block: 'nearest'}); const r = el.getBoundingClientRect(); return [r.x, r.y, r.width, r.height];"
            guard let values = try? await webView.callAsyncJavaScript(rectScript, arguments: [:], in: nil, contentWorld: .page) as? [Double],
                  values.count == 4, values[2] > 0, values[3] > 0 else { return nil }
            let rect = CGRect(x: values[0], y: values[1], width: values[2], height: values[3]).insetBy(dx: -6, dy: -6)
            configuration.rect = rect.intersection(webView.bounds)
        }
        guard let image = try? await webView.takeSnapshot(configuration: configuration),
              let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:]) else { return nil }
        return (try? png.write(to: url, options: .atomic)) == nil ? nil : url
    }
}
