import AppKit
import SwiftTerm

/// A shell running in the bottom dock. One per app (and one for Orc itself), kept alive while the dock is closed or another tab is open.
final class TerminalSession: NSObject, ObservableObject, LocalProcessTerminalViewDelegate {
    let key: String
    let folder: String
    let view: LocalProcessTerminalView
    private let command: (executable: String, arguments: [String])?
    @Published private(set) var running = false
    @Published private(set) var exitStatus: Int32?

    init(key: String, folder: String, command: (executable: String, arguments: [String])? = nil) {
        self.key = key
        self.folder = folder
        self.command = command
        view = LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 600, height: 240))
        super.init()
        view.processDelegate = self
        view.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        view.nativeBackgroundColor = NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(srgbRed: 0.106, green: 0.106, blue: 0.106, alpha: 1) : NSColor.white
        }
        view.nativeForegroundColor = .labelColor
        start()
    }

    func start() {
        let shell = ProcessInfo.processInfo.environment["SHELL"].flatMap { FileManager.default.isExecutableFile(atPath: $0) ? $0 : nil } ?? "/bin/zsh"
        var environment = ProcessInfo.processInfo.environment
        environment["TERM"] = "xterm-256color"
        environment["COLORTERM"] = "truecolor"
        environment["TERM_PROGRAM"] = "Orc"
        environment["ORC_APP_DIR"] = folder
        let directory = FileManager.default.fileExists(atPath: folder) ? folder : NSHomeDirectory()
        view.startProcess(executable: command?.executable ?? shell, args: command?.arguments ?? ["-l"], environment: environment.map { "\($0.key)=\($0.value)" }, execName: nil, currentDirectory: directory)
        exitStatus = nil
        running = true
        AppLog.info("Terminal started in \(directory)", source: "host", app: key == TerminalSessions.hostKey ? nil : key)
    }

    func restart() {
        if running { view.terminate() }
        view.getTerminal().resetToInitialState()
        start()
    }

    func stop() {
        if running { view.terminate() }
        running = false
    }

    // MARK: LocalProcessTerminalViewDelegate

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        DispatchQueue.main.async { [self] in
            running = false
            exitStatus = exitCode
        }
    }
}

enum TerminalSessions {
    static let hostKey = "orc"

    @MainActor private static var sessions: [String: TerminalSession] = [:]

    /// The shell for an app (its folder), or for Orc itself when `key` is nil (the home folder).
    @MainActor static func session(key: String?, folder: String?) -> TerminalSession {
        let id = key ?? hostKey
        if let existing = sessions[id] { return existing }
        let created = TerminalSession(key: id, folder: folder ?? NSHomeDirectory())
        sessions[id] = created
        return created
    }

    @MainActor static func close(key: String) {
        sessions.removeValue(forKey: key)?.stop()
    }
}


/// A dedicated terminal for a resumed agent chat. Opening the same chat again focuses its existing window.
@MainActor
final class AgentSessionTerminal: NSObject, NSWindowDelegate {
    private static var windows: [String: AgentSessionTerminal] = [:]
    private let key: String
    private let terminal: TerminalSession
    private let window: NSWindow

    static func open(key: String, title: String, directory: String?, executable: String, arguments: [String]) {
        let controller = windows[key] ?? AgentSessionTerminal(key: key, title: title, directory: directory,
                                                               executable: executable, arguments: arguments)
        windows[key] = controller
        NSApp.activate(ignoringOtherApps: true)
        controller.window.makeKeyAndOrderFront(nil)
        controller.window.makeFirstResponder(controller.terminal.view)
    }

    private init(key: String, title: String, directory: String?, executable: String, arguments: [String]) {
        self.key = key
        terminal = TerminalSession(key: key, folder: directory ?? NSHomeDirectory(), command: (executable, arguments))
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 880, height: 560),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init()
        window.title = title
        window.isReleasedWhenClosed = false
        window.contentView = terminal.view
        window.delegate = self
        window.center()
    }

    func windowWillClose(_ notification: Notification) {
        terminal.stop()
        Self.windows.removeValue(forKey: key)
    }
}
