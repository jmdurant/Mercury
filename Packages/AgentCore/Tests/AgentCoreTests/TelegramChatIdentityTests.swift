import XCTest
import AgentCore

final class TelegramChatIdentityTests: XCTestCase {
    func testInvisibleTitlesDoNotImplySpam() {
        for title in ["", " \t\n", "\u{200B}\u{FEFF}", "\u{2800}", "\u{3164}", "\u{2067}\u{200D}", "\u{301}"] {
            let row = TelegramChatIdentity(chatID: -12345678, title: title)
            XCTAssertEqual(row.title, "Unnamed chat · 345678")
            XCTAssertNil(row.filterReason)
            XCTAssertFalse(row.canMatchByTitle)
        }
    }

    func testNameThenHandleFallbacksAreDisplayOnly() {
        let name = TelegramChatIdentity(chatID: 1, title: " ", firstName: " Jo ", lastName: "Li", username: "jo")
        XCTAssertEqual(name.title, "Jo Li")
        XCTAssertFalse(name.canMatchByTitle)
        let handle = TelegramChatIdentity(chatID: 2, title: "", firstName: "\u{200C}", username: "jo")
        XCTAssertEqual(handle.title, "@jo")
        XCTAssertNil(handle.filterReason)
        XCTAssertFalse(handle.canMatchByTitle)
    }

    func testPreservesRealTitlesAndComposedCharacters() {
        let row = TelegramChatIdentity(chatID: 1, title: "  👩🏽‍💻\nCafe\u{301}  ", firstName: "Other")
        XCTAssertEqual(row.title, "👩🏽‍💻 Café")
        XCTAssertTrue(row.canMatchByTitle)
        XCTAssertNil(TelegramChatIdentity(chatID: 2, title: "Deleted Account").filterReason)
    }

    func testFilteringUsesExplicitMetadataEvenWithReadableNames() {
        let deleted = TelegramChatIdentity(chatID: 1, title: "", deleted: true)
        XCTAssertEqual(deleted.filterReason, "Deleted account")
        XCTAssertFalse(deleted.title.isEmpty)
        let scam = TelegramChatIdentity(chatID: 2, title: "Support", scam: true)
        XCTAssertEqual(scam.filterReason, "Marked as scam by Telegram")
        XCTAssertFalse(scam.canMatchByTitle)
        XCTAssertEqual(TelegramChatIdentity(chatID: 3, title: "Team", fake: true).filterReason, "Marked as fake by Telegram")
        XCTAssertEqual(TelegramChatIdentity(chatID: 4, title: "Joe", blocked: true).filterReason, "Blocked")
    }
}
