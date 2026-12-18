import XCTest
import AgentCore

final class ConversationInboxTests: XCTestCase {
    @MainActor
    func testExplicitLinksAreUniqueScopedAndRevocable() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let inbox = ConversationInbox(defaults: defaults)
        inbox.link(chat: 11, to: "main", gateway: "one")
        inbox.togglePin("main", gateway: "one")
        XCTAssertNil(inbox.linkedAgent(11, gateway: "two"))
        XCTAssertFalse(inbox.isPinned("main", gateway: "two"))
        inbox.link(chat: 12, to: "main", gateway: "one")
        XCTAssertNil(inbox.linkedAgent(11, gateway: "one"))
        inbox.link(chat: 12, to: "research", gateway: "one")
        XCTAssertNil(inbox.linkedChat("main", gateway: "one"))
        let restored = ConversationInbox(defaults: defaults)
        XCTAssertEqual(restored.linkedChat("research", gateway: "one"), 12)
        restored.link(chat: 12, to: nil, gateway: "one")
        XCTAssertNil(restored.linkedAgent(12, gateway: "one"))
        restored.link(chat: 13, to: "main", gateway: "two")
        restored.clearTelegramLinks()
        XCTAssertNil(restored.linkedChat("main", gateway: "two"))
        XCTAssertTrue(restored.isPinned("main", gateway: "one"))
        restored.togglePin("main", gateway: "one")
        XCTAssertFalse(restored.isPinned("main", gateway: "one"))
    }
}
