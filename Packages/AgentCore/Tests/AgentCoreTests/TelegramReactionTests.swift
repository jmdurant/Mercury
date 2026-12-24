import XCTest
@testable import AgentCore

final class TelegramReactionTests: XCTestCase {
    let mine = TelegramReaction(emoji: "👍", count: 2, chosen: true)
    let theirs = TelegramReaction(emoji: "🔥", count: 3, chosen: false)

    func testAvailableChoicesKeepRemovalsAndDiscardDuplicates() {
        let choices = TelegramReaction.options(current: [mine, theirs], allowed: ["🔥", "?", "🔥", "", "❤️"])
        XCTAssertEqual(choices.map(\.emoji), ["👍", "🔥", "❤️"])
        XCTAssertEqual(choices.map(\.label), ["✓ 👍 2", "🔥 3", "❤️"])
        XCTAssertEqual(TelegramReaction.options(current: [mine, theirs], allowed: []), [mine])
    }

    @MainActor func testRejectedChangeAndRetryWithExactDestination() async {
        let picker = TelegramReactionPicker(chat: -123, message: 9_000_000_001)
        await picker.load { _, _ in throw URLError(.notConnectedToInternet) }
        XCTAssertNotNil(picker.error)
        await picker.load { _, _ in [self.mine, self.theirs] }
        XCTAssertNil(picker.error)
        let rejected = await picker.choose(mine) { chat, message, emoji, remove in
            XCTAssertEqual(chat, -123)
            XCTAssertEqual(message, 9_000_000_001)
            XCTAssertEqual(emoji, "👍")
            XCTAssertTrue(remove)
            throw URLError(.networkConnectionLost)
        }
        XCTAssertFalse(rejected)
        XCTAssertNotNil(picker.error)
        XCTAssertFalse(picker.busy)
        XCTAssertEqual(picker.choices, [mine, theirs])
        let retry = await picker.choose(theirs) { _, _, emoji, remove in
            XCTAssertEqual(emoji, "🔥")
            XCTAssertFalse(remove)
            let duplicate = await picker.choose(self.mine) { _, _, _, _ in XCTFail("Duplicate tap") }
            XCTAssertFalse(duplicate)
        }
        XCTAssertTrue(retry)
        XCTAssertNil(picker.error)
        let stale = await picker.choose(.init(emoji: "👍", count: 2, chosen: false)) { _, _, _, _ in
            XCTFail("Unlisted action")
        }
        XCTAssertFalse(stale)
    }
}
