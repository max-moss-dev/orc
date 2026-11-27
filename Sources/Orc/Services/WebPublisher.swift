import Foundation

/// Why an app cannot be published, in words for the user.
struct WebPublishFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// Turns an app into a static site: a copy of its files without anything that must stay on the Mac, a standalone
/// `window.orc` (`orc-web.js`) so the pages run without Orc, and what a phone needs to add it to the home screen.
enum WebPublisher {
    struct Staged: Equatable {
        /// Files left out because they only make sense on the Mac (the backend's code).
        var skipped: [String] = []
        /// Something worth telling the user that did not stop the publish.
        var notice: String?
    }

    /// Folders and files that never go into the site.
    private static let excludedNames: Set<String> = [".git", "node_modules", ".DS_Store", "__pycache__", ".venv", "venv"]
    private static let textExtensions: Set<String> = ["html", "htm", "css", "js", "mjs", "cjs", "json", "svg", "txt", "md", "webmanifest", "ts", "py"]

    /// Copies `source` into the empty folder `destination` and prepares it as a site.
    /// - Throws: `WebPublishFailure` when the app cannot work as a static site or a file looks like it holds a secret.
    static func stage(source: URL, manifest: RuntimeWebAppManifest, into destination: URL) throws -> Staged {
        if manifest.backend?.servesUI == true {
            throw WebPublishFailure(message: "This app's pages come from its backend, so it cannot be published as a static site.")
        }
        let manager = FileManager.default
        var staged = Staged()
        let backendEntry = manifest.backend.map { Self.normalized($0.entry) }
        let root = source.resolvingSymlinksInPath()
        guard let enumerator = manager.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: []) else {
            throw WebPublishFailure(message: "The app folder could not be read.")
        }
        var findings: [SecretFinding] = []
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if excludedNames.contains(url.lastPathComponent) || url.lastPathComponent.hasPrefix(".staging-") {
                if values?.isDirectory == true { enumerator.skipDescendants() }
                continue
            }
            // A link could point outside the app folder; the site never follows one.
            if values?.isSymbolicLink == true { continue }
            let relative = String(url.path.dropFirst(root.path.count + 1))
            if values?.isDirectory == true { continue }
            if let backendEntry, normalized(relative) == backendEntry {
                staged.skipped.append(relative)
                continue
            }
            let target = destination.appendingPathComponent(relative)
            try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try manager.copyItem(at: url, to: target)
            if textExtensions.contains(url.pathExtension.lowercased()),
               let text = try? String(contentsOf: url, encoding: .utf8) {
                findings += SecretScanner.scan(text: text, file: relative)
            } else if let finding = SecretScanner.fileNameFinding(relative) {
                findings.append(finding)
            }
        }
        guard findings.isEmpty else {
            throw WebPublishFailure(message: SecretScanner.message(for: findings, action: "publish"))
        }

        let entry = manifest.entry.isEmpty ? "index.html" : manifest.entry
        guard manager.fileExists(atPath: destination.appendingPathComponent(entry).path) else {
            throw WebPublishFailure(message: "The app's entry page (\(entry)) is missing.")
        }
        // Pages serves index.html at the root; an app whose entry has another name gets a redirect.
        if normalized(entry) != "index.html" {
            let index = destination.appendingPathComponent("index.html")
            if !manager.fileExists(atPath: index.path) {
                try """
                <!doctype html><meta charset="utf-8"><meta http-equiv="refresh" content="0; url=\(escapeAttribute(entry))">
                <a href="\(escapeAttribute(entry))">Open</a>
                """.write(to: index, atomically: true, encoding: .utf8)
            }
        }
        try inject(into: destination, manifest: manifest)
        try shim(manifest: manifest).write(to: destination.appendingPathComponent("orc-web.js"), atomically: true, encoding: .utf8)
        try webManifest(manifest, entry: entry).write(to: destination.appendingPathComponent("manifest.webmanifest"), atomically: true, encoding: .utf8)
        // Pages would otherwise run the files through Jekyll, which drops folders that start with an underscore.
        try Data().write(to: destination.appendingPathComponent(".nojekyll"))

        if manifest.backend != nil {
            staged.notice = "This app has a backend. It does not run on the web, so what needs the backend will not work there."
        }
        return staged
    }

    // MARK: Pages

    /// Adds the shim and the home-screen tags to every HTML page, with a path that fits how deep the page sits.
    private static func inject(into folder: URL, manifest: RuntimeWebAppManifest) throws {
        let manager = FileManager.default
        guard let enumerator = manager.enumerator(at: folder, includingPropertiesForKeys: nil) else { return }
        for case let url as URL in enumerator where ["html", "htm"].contains(url.pathExtension.lowercased()) {
            guard var html = try? String(contentsOf: url, encoding: .utf8), !html.contains("orc-web.js") else { continue }
            let depth = url.deletingLastPathComponent().path.dropFirst(folder.path.count).split(separator: "/").count
            let prefix = String(repeating: "../", count: depth)
            var tags = "<script src=\"\(prefix)orc-web.js\"></script>\n"
            if !html.lowercased().contains("rel=\"manifest\"") {
                tags += "<link rel=\"manifest\" href=\"\(prefix)manifest.webmanifest\">\n"
            }
            if !html.lowercased().contains("name=\"viewport\"") {
                tags += "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1, viewport-fit=cover\">\n"
            }
            tags += "<meta name=\"apple-mobile-web-app-capable\" content=\"yes\">\n"
            tags += "<meta name=\"apple-mobile-web-app-title\" content=\"\(escapeAttribute(manifest.name))\">\n"
            if let head = html.range(of: "<head[^>]*>", options: [.regularExpression, .caseInsensitive]) {
                html.insert(contentsOf: "\n" + tags, at: head.upperBound)
            } else if let doc = html.range(of: "<html[^>]*>", options: [.regularExpression, .caseInsensitive]) {
                html.insert(contentsOf: "\n<head>\n" + tags + "</head>", at: doc.upperBound)
            } else {
                html = tags + html
            }
            try html.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    private static func webManifest(_ manifest: RuntimeWebAppManifest, entry: String) throws -> String {
        let object: [String: Any] = [
            "name": manifest.name,
            "short_name": String(manifest.name.prefix(12)),
            "description": manifest.details,
            "start_url": "./" + entry,
            "scope": "./",
            "display": "standalone",
            "background_color": "#111113",
            "theme_color": "#111113",
        ]
        let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self)
    }

    private static func normalized(_ path: String) -> String {
        var value = path
        while value.hasPrefix("./") { value.removeFirst(2) }
        return value
    }

    private static func escapeAttribute(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;")
    }

    // MARK: The shim

    /// `window.orc` for a page that runs on its own. State, settings, the clipboard and links work; everything that needs
    /// the Mac (backend, terminal, memory, island, web surfaces) says it is not available, the way the phone shim does.
    static func shim(manifest: RuntimeWebAppManifest) -> String {
        let defaults: [String: Any] = Dictionary(uniqueKeysWithValues: (manifest.settings ?? []).map { spec in
            (spec.id, spec.defaultValue.json)
        })
        let data = (try? JSONSerialization.data(withJSONObject: defaults, options: [.sortedKeys])) ?? Data("{}".utf8)
        let defaultsJSON = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "</", with: "<\\/")
        let key = "orc.web." + manifest.id
        return shimSource
            .replacingOccurrences(of: "__KEY__", with: key.replacingOccurrences(of: "\\", with: "").replacingOccurrences(of: "'", with: ""))
            .replacingOccurrences(of: "__DEFAULTS__", with: defaultsJSON)
    }

    private static let shimSource = #"""
    // Orc standalone runtime: lets a page written for Orc run in a plain browser.
    (() => {
      if (window.orc) return;
      const KEY = '__KEY__';
      const DEFAULTS = __DEFAULTS__;
      const read = (name, fallback) => { try { const v = localStorage.getItem(KEY + '.' + name); return v == null ? fallback : JSON.parse(v); } catch { return fallback; } };
      const write = (name, value) => { try { localStorage.setItem(KEY + '.' + name, JSON.stringify(value)); } catch {} };
      const unavailable = name => Promise.reject(Object.assign(new Error(name + ' is not available on the web'), { code: 'unavailable_on_target' }));
      const copyText = async text => {
        try { await navigator.clipboard.writeText(text); }
        catch {
          const area = document.createElement('textarea');
          area.value = text; document.body.appendChild(area); area.select();
          document.execCommand('copy'); area.remove();
        }
        return { ok: true };
      };
      const local = {
        getCapabilities: () => ({ permissions: [], device: 'web', standalone: true }),
        getAppState: () => ({ values: read('state', {}) }),
        setAppState: p => { write('state', (p && p.values) || {}); return { ok: true }; },
        copyToClipboard: p => copyText(String((p && p.text) ?? '')),
        openURL: p => { window.open(p.url, '_blank', 'noopener'); return { ok: true }; },
        notify: async p => {
          try {
            if ('Notification' in window) {
              if (Notification.permission === 'default') await Notification.requestPermission();
              if (Notification.permission === 'granted') new Notification(p.title || '', { body: p.body || '' });
            }
          } catch {}
          return { ok: true };
        },
        getClipboardHistory: () => ({ items: [], changeCount: 0 }),
      };
      const invoke = (method, params = {}) => local[method]
        ? Promise.resolve().then(() => local[method](params))
        : unavailable(method);
      const listeners = new Set();
      const values = Object.assign({}, DEFAULTS, read('settings', {}));
      const zone = name => ({
        zone: name,
        update: () => Promise.resolve({ ok: true }),
        end: () => Promise.resolve({ ok: true }),
        resize: () => Promise.resolve({ ok: true }),
        post: () => Promise.resolve({ ok: true }),
        on: () => () => {},
      });
      const orc = {
        environment: { kind: 'runtimeWeb', version: 1, device: 'web', surface: 'main', standalone: true, permissions: [] },
        invoke,
        subscribe(method, callback, onError = console.error, interval = 3000) {
          let stopped = false;
          const tick = async () => { try { const v = await invoke(method); if (!stopped) callback(v); } catch (e) { if (!stopped) onError(e); } };
          const timer = setInterval(tick, Math.max(1000, interval));
          window.addEventListener('pagehide', () => { stopped = true; clearInterval(timer); }, { once: true });
          tick();
          return () => { stopped = true; clearInterval(timer); };
        },
        settings: {
          values,
          get: id => values[id],
          all: () => Object.assign({}, values),
          set(id, value) {
            values[id] = value; write('settings', values);
            for (const cb of listeners) { try { cb(id, value, Object.assign({}, values)); } catch (e) { console.error(e); } }
            return Promise.resolve({ ok: true });
          },
          on(cb) { listeners.add(cb); return () => listeners.delete(cb); },
        },
        tools: { handlers: {}, register(name, handler) { this.handlers[name] = handler; } },
        surfaces: { list: () => Promise.resolve([]), post: () => Promise.resolve({ ok: true }), on: () => () => {} },
        surface: zone,
        get island() { return zone('island'); },
        app: { open: () => Promise.resolve({ ok: true }) },
        web: new Proxy({}, { get: () => () => unavailable('web') }),
        media: new Proxy({}, { get: () => () => unavailable('media') }),
        ai: { generateImage: () => unavailable('generateImage') },
        backend: {
          fetch: () => unavailable('backend'),
          status: () => Promise.resolve({ running: false, state: 'unavailable' }),
          logs: () => Promise.resolve({ lines: [] }),
          restart: () => unavailable('backend'),
        },
      };
      for (const name of ['getCapabilities', 'getAppState', 'setAppState', 'copyToClipboard', 'openURL', 'notify',
        'getStorageUsage', 'scanStorageFolders', 'getCPUUsage', 'getMemoryUsage', 'getActiveApps', 'getAppIcon',
        'performActiveAppAction', 'createTask', 'listTasks', 'getTask', 'appendTask', 'runTerminalCommand',
        'startTerminalSession', 'listTerminalSessions', 'readTerminalSession', 'sendTerminalInput', 'stopTerminalSession', 'reloadApps']) {
        orc[name] = (params = {}) => invoke(name, params);
      }
      orc.notify = (titleOrParams, body) => invoke('notify', typeof titleOrParams === 'string' ? { title: titleOrParams, body: body || '' } : titleOrParams);
      window.orc = orc;
    })();
    """#
}

// MARK: - Publishing to GitHub Pages

/// One app's web address and where its last publish stands.
struct WebPublishState: Equatable {
    var url: URL?
    var publishedAt: Date?
    var busy = false
    var error: String?
    var notice: String?
}

/// Publishes an app to GitHub Pages: pushes the staged site to the `gh-pages` branch of the app's own repository and turns
/// Pages on for it. The user's GitHub account does the hosting, so there is nothing for Orc to run or pay for.
@MainActor
final class WebPublishService: ObservableObject {
    static let shared = WebPublishService()

    @Published private(set) var states: [UUID: WebPublishState] = [:]

    func state(for app: MiniAppDefinition) -> WebPublishState {
        if let state = states[app.id] { return state }
        let saved = Self.savedAddress(for: app.id)
        return WebPublishState(url: saved?.url, publishedAt: saved?.date)
    }

    /// `owner/repo` from an https or ssh GitHub URL.
    nonisolated static func repository(from remote: String) -> (owner: String, name: String)? {
        var path = remote.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["https://github.com/", "git@github.com:", "ssh://git@github.com/"] where path.hasPrefix(prefix) {
            path.removeFirst(prefix.count)
            if path.hasSuffix(".git") { path.removeLast(4) }
            let parts = path.split(separator: "/").map(String.init)
            guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
            return (parts[0], parts[1])
        }
        return nil
    }

    func publish(_ app: MiniAppDefinition) async {
        guard let path = app.runtimeFolderPath, let manifest = app.runtimeWebManifest else { return }
        guard let token = GitHubAccountService.shared.token else { fail(app, GitHubError.notConnected); return }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        update(app.id) { $0.busy = true; $0.error = nil; $0.notice = nil }
        do {
            let remote = try await Task.detached { () -> String in
                guard let remote = try? AppVersionControl.git(["remote", "get-url", "origin"], in: folder), !remote.isEmpty else {
                    throw WebPublishFailure(message: "Put the app on GitHub first (Create repo, above), then publish it.")
                }
                return remote
            }.value
            guard let repo = Self.repository(from: remote) else {
                throw WebPublishFailure(message: "Only apps on GitHub can be published to the web.")
            }
            let staged = try await Task.detached { () -> Staged in
                try Self.pushSite(from: folder, manifest: manifest, remote: remote, token: token)
            }.value
            let address = try await GitHubAccountService.shared.enablePages(owner: repo.owner, repo: repo.name, branch: "gh-pages")
            Self.save(address: address, for: app.id)
            update(app.id) {
                $0.busy = false
                $0.url = address
                $0.publishedAt = Date()
                $0.notice = staged.notice ?? "GitHub needs a minute or two to put it online."
            }
        } catch { fail(app, error) }
    }

    typealias Staged = WebPublisher.Staged

    /// Stages the site, commits it as a one-commit history and force-pushes it to `gh-pages`. That branch only ever holds
    /// the generated site, so replacing it is how a new version goes out.
    nonisolated private static func pushSite(from source: URL, manifest: RuntimeWebAppManifest, remote: String, token: String) throws -> Staged {
        let manager = FileManager.default
        let staging = manager.temporaryDirectory.appendingPathComponent("orc-web-" + UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: staging) }
        let staged = try WebPublisher.stage(source: source, manifest: manifest, into: staging)
        _ = try AppVersionControl.git(["init", "-b", "gh-pages"], in: staging)
        _ = try AppVersionControl.git(["add", "-A"], in: staging)
        _ = try AppVersionControl.git(["-c", "user.name=Orc", "-c", "user.email=orc@localhost", "commit", "-m", "Publish \(manifest.name)"], in: staging)
        _ = try AppVersionControl.git(["remote", "add", "origin", remote], in: staging)
        _ = try AppVersionControl.git(["push", "--force", "origin", "gh-pages"], in: staging, token: token)
        return staged
    }

    private func update(_ id: UUID, _ change: (inout WebPublishState) -> Void) {
        var state = states[id] ?? WebPublishState(url: Self.savedAddress(for: id)?.url, publishedAt: Self.savedAddress(for: id)?.date)
        change(&state)
        states[id] = state
    }

    private func fail(_ app: MiniAppDefinition, _ error: Error) {
        update(app.id) { $0.busy = false; $0.error = error.localizedDescription }
    }

    // MARK: Remembering the address

    private static func key(_ id: UUID) -> String { "OrcWebPublish." + id.uuidString }

    private static func save(address: URL, for id: UUID) {
        UserDefaults.standard.set(["url": address.absoluteString, "date": Date().timeIntervalSince1970], forKey: key(id))
    }

    private static func savedAddress(for id: UUID) -> (url: URL, date: Date)? {
        guard let saved = UserDefaults.standard.dictionary(forKey: key(id)),
              let text = saved["url"] as? String, let url = URL(string: text) else { return nil }
        return (url, Date(timeIntervalSince1970: saved["date"] as? Double ?? 0))
    }
}
