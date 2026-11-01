import Testing
@testable import Orc

@Suite struct AppActionTests {
    @Test func pinnedActionsRoundTripInMenuOrder() {
        let raw = AppAction.encode([.chat, .logs, .files])
        #expect(raw == "files,logs,chat")
        #expect(AppAction.decode(raw) == [.files, .logs, .chat])
        #expect(AppAction.decode("files,bogus,,chat") == [.files, .chat])
        #expect(AppAction.decode("") == [])
    }

    @Test func existingToolbarButtonsStayPinnedByDefault() {
        #expect(AppAction.defaultPinned == [.files, .versions, .chat])
        #expect(AppAction.decode(AppAction.encode(AppAction.defaultPinned)) == AppAction.defaultPinned)
    }

    @Test func withoutAnAppOnlyChatShows() {
        #expect(AppAction.allCases.filter { $0.isAvailable(for: nil) } == [.chat])
    }

    @Test func submenuGoesWhereThereIsRoom() {
        #expect(SubmenuPlacement.choose(roomLeft: 300, roomRight: 300, width: 150) == .left)
        #expect(SubmenuPlacement.choose(roomLeft: 105, roomRight: 300, width: 150) == .right)
        #expect(SubmenuPlacement.choose(roomLeft: 105, roomRight: 29, width: 150) == .over)
        #expect(SubmenuPlacement.choose(roomLeft: 156, roomRight: 0, width: 150) == .left)
    }
}
