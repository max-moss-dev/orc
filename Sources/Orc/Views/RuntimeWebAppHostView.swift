import SwiftUI
import WebKit

struct RuntimeWebAppHostView: View {
    @ObservedObject var store: AppStore
    var miniApp: MiniAppDefinition

    private var folderURL: URL? {
        guard let path = miniApp.runtimeFolderPath, !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    private var entryURL: URL? {
        guard let folderURL,
              let entry = miniApp.runtimeWebManifest?.entry,
              !entry.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            return folderURL?.appendingPathComponent("index.html")
        }
        return folderURL.appendingPathComponent(entry)
    }

    var body: some View {
        if let folderURL, let entryURL {
            RuntimeWebView(
                store: store,
                miniApp: miniApp,
                folderURL: folderURL,
                entryURL: entryURL,
                reloadToken: miniApp.runtimeVersionToken ?? ""
            )
        } else {
            ContentUnavailableView(
                "Web App Unavailable",
                systemImage: "exclamationmark.triangle",
                description: Text("This runtime web app folder or entry file is missing.")
            )
        }
    }
}

private struct RuntimeWebView: NSViewRepresentable {
    @ObservedObject var store: AppStore
    var miniApp: MiniAppDefinition
    var folderURL: URL
    var entryURL: URL
    var reloadToken: String

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.preferences.setValue(true, forKey: "developerExtrasEnabled")
        configuration.userContentController.addScriptMessageHandler(context.coordinator, contentWorld: .page, name: "orcBridge")
        configuration.userContentController.addUserScript(WKUserScript(
            source: injectedBridgeScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        ))

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.setValue(false, forKey: "drawsBackground")
        webView.allowsMagnification = true
        load(entryURL: entryURL, folderURL: folderURL, into: webView)
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        let coordinator = context.coordinator
        coordinator.store = store
        coordinator.miniApp = miniApp
        let signature = entryURL.path + "::" + reloadToken
        guard coordinator.lastSignature != signature else { return }
        coordinator.lastSignature = signature
        load(entryURL: entryURL, folderURL: folderURL, into: webView)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(store: store, miniApp: miniApp)
    }

    private func load(entryURL: URL, folderURL: URL, into webView: WKWebView) {
        webView.loadFileURL(entryURL, allowingReadAccessTo: folderURL)
    }

    private var injectedBridgeScript: String {
        """
        window.orc = {
          environment: {
            kind: 'runtimeWeb',
                        version: 1,
                        permissions: \(permissionsJSONString)
                    },
                    invoke(method, params = {}) {
                        return window.webkit.messageHandlers.orcBridge.postMessage({ method, params });
                    },
                    createTask(params) {
                        return this.invoke('createTask', params);
                    },
                    listTasks(params = {}) {
                        return this.invoke('listTasks', params);
                    },
                    getTask(params) {
                        return this.invoke('getTask', params);
                    },
                    appendTask(params) {
                        return this.invoke('appendTask', params);
                    },
                    copyToClipboard(params) {
                        return this.invoke('copyToClipboard', params);
                    },
                    openURL(params) {
                        return this.invoke('openURL', params);
                    },
                    runTerminalCommand(params) {
                        return this.invoke('runTerminalCommand', params);
                    },
                    startTerminalSession(params) {
                        return this.invoke('startTerminalSession', params);
                    },
                    listTerminalSessions(params = {}) {
                        return this.invoke('listTerminalSessions', params);
                    },
                    readTerminalSession(params) {
                        return this.invoke('readTerminalSession', params);
                    },
                    sendTerminalInput(params) {
                        return this.invoke('sendTerminalInput', params);
                    },
                    stopTerminalSession(params) {
                        return this.invoke('stopTerminalSession', params);
                    },
                    reloadApps() {
                        return this.invoke('reloadApps', {});
                    }
        };
        """
    }

        private var permissionsJSONString: String {
                let permissions = miniApp.runtimeWebManifest?.permissions.map(\.rawValue) ?? []
                guard let data = try? JSONSerialization.data(withJSONObject: permissions, options: []),
                            let string = String(data: data, encoding: .utf8) else {
                        return "[]"
                }
                return string
        }

        final class Coordinator: NSObject, WKScriptMessageHandlerWithReply {
                var store: AppStore
                var miniApp: MiniAppDefinition
        var lastSignature = ""

                init(store: AppStore, miniApp: MiniAppDefinition) {
                        self.store = store
                        self.miniApp = miniApp
                }

                func userContentController(
                        _ userContentController: WKUserContentController,
                        didReceive message: WKScriptMessage,
                        replyHandler: @escaping (Any?, String?) -> Void
                ) {
                        guard let body = message.body as? [String: Any],
                                    let method = body["method"] as? String
                        else {
                                replyHandler(nil, "Invalid bridge payload")
                                return
                        }

                        let params = body["params"] as? [String: Any] ?? [:]
                        Task { @MainActor in
                                do {
                                        let result = try store.performRuntimeWebBridgeCall(method: method, params: params, miniApp: miniApp)
                                        replyHandler(result, nil)
                                } catch {
                                        replyHandler(nil, error.localizedDescription)
                                }
                        }
                }
    }
}
