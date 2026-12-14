import Foundation
import Testing
@testable import Orc

struct ShellIntegrationTests {
    private func tempRC(_ text: String?) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("orc-zshrc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(".zshrc")
        if let text { try text.write(to: url, atomically: true, encoding: .utf8) }
        return url
    }

    @Test func connectKeepsExistingLinesAndNeverDoubles() throws {
        let url = try tempRC("export A=1\nalias ll='ls -l'\n")
        try ShellIntegration.setConnected(true, zshrcURL: url)
        try ShellIntegration.setConnected(true, zshrcURL: url)
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(text.hasPrefix("export A=1\nalias ll='ls -l'\n"))
        #expect(text.components(separatedBy: ShellIntegration.beginMarker).count == 2)
        #expect(ShellIntegration.isConnected(zshrcURL: url))
        #expect(FileManager.default.fileExists(atPath: url.appendingPathExtension("orc-backup").path))
    }

    @Test func disconnectRestoresTheOriginalText() throws {
        let original = "export A=1\nalias ll='ls -l'\n"
        let url = try tempRC(original)
        try ShellIntegration.setConnected(true, zshrcURL: url)
        try ShellIntegration.setConnected(false, zshrcURL: url)
        #expect(try String(contentsOf: url, encoding: .utf8) == original)
        #expect(!ShellIntegration.isConnected(zshrcURL: url))
    }

    @Test func connectCreatesMissingFileAndDisconnectLeavesNoneBehind() throws {
        let url = try tempRC(nil)
        try ShellIntegration.setConnected(false, zshrcURL: url)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        try ShellIntegration.setConnected(true, zshrcURL: url)
        #expect(ShellIntegration.isConnected(zshrcURL: url))
    }
}
