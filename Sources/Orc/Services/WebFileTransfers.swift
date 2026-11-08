import AppKit
import UniformTypeIdentifiers
import WebKit

/// What a browser does for files and WKWebView leaves to the host: the panel behind `<input type="file">`, and saving
/// downloads (an `<a download>` link, a blob or data URL, a response the page cannot show).
@MainActor
enum WebFileTransfers {
    /// Shows the open panel for a file input. Without it, clicking a file input in a web view does nothing.
    static func chooseFiles(_ parameters: WKOpenPanelParameters, from webView: WKWebView, app: String, completion: @escaping ([URL]?) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = parameters.allowsDirectories
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.prompt = "Choose"
        NSApp.activate(ignoringOtherApps: true)
        let finish: (NSApplication.ModalResponse) -> Void = { response in
            let urls = response == .OK ? panel.urls : nil
            if let urls { AppLog.info("File input: \(urls.count) file(s) chosen", source: "web", app: app) }
            completion(urls)
        }
        if let window = webView.window, window.isVisible, !(window is NSPanel) {
            panel.beginSheetModal(for: window, completionHandler: finish)
        } else {
            panel.begin(completionHandler: finish)
        }
    }

    /// True when a navigation should become a download instead of replacing the page.
    static func shouldDownload(_ action: WKNavigationAction) -> Bool {
        if action.shouldPerformDownload { return true }
        guard let url = action.request.url, action.targetFrame?.isMainFrame != false else { return false }
        return url.scheme == "blob" || (url.scheme == "data" && !url.absoluteString.hasPrefix("data:text/html"))
    }

    static func adopt(_ download: WKDownload, app: String) {
        let delegate = DownloadSaver(app: app)
        savers[ObjectIdentifier(download)] = delegate
        download.delegate = delegate
    }

    fileprivate static var savers: [ObjectIdentifier: DownloadSaver] = [:]
}

/// Asks where to save a download (the Downloads folder by default, with the page's file name) and logs the result.
@MainActor
private final class DownloadSaver: NSObject, WKDownloadDelegate {
    let app: String
    private var destination: URL?

    init(app: String) { self.app = app }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String, completionHandler: @escaping (URL?) -> Void) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggestedFilename.isEmpty ? "download" : suggestedFilename
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        panel.canCreateDirectories = true
        NSApp.activate(ignoringOtherApps: true)
        let finish: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK, let url = panel.url else {
                completionHandler(nil)
                self?.forget(download)
                return
            }
            // WebKit refuses to write over an existing file; the panel already asked the user to replace it.
            try? FileManager.default.removeItem(at: url)
            self?.destination = url
            completionHandler(url)
        }
        if let window = download.webView?.window, window.isVisible, !(window is NSPanel) {
            panel.beginSheetModal(for: window, completionHandler: finish)
        } else {
            panel.begin(completionHandler: finish)
        }
    }

    func downloadDidFinish(_ download: WKDownload) {
        AppLog.info("Saved \(destination?.lastPathComponent ?? "download")", source: "web", app: app)
        forget(download)
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        AppLog.error("Download failed: \(error.localizedDescription)", source: "web", app: app)
        forget(download)
    }

    private func forget(_ download: WKDownload) {
        WebFileTransfers.savers[ObjectIdentifier(download)] = nil
    }
}
