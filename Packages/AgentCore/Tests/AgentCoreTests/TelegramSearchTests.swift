import XCTest
@testable import AgentCore

final class TelegramSearchTests: XCTestCase {
    @MainActor private func settle(_ model: TelegramSearch) async {
        for _ in 0..<1000 where model.loading { await Task.yield() }
        XCTAssertFalse(model.loading)
    }

    @MainActor func testPaginationRetryAndRepeatedOffset() async {
        var calls = [String]()
        let model = TelegramSearch(chat: 8) { chat, query, offset in
            XCTAssertEqual(query, "work")
            calls.append(offset)
            if calls.count == 2 { throw URLError(.networkConnectionLost) }
            let ids: [Int64] = offset.isEmpty ? [23, 22] : [22, 21]
            return .init(hits: ids.map { .init(id: $0, chat: chat, sender: "You", preview: query, date: 1) }, next: "opaque:123")
        }
        model.search(" work\n", debounce: false)
        await settle(model)
        XCTAssertTrue(model.hasMore)
        model.more()
        model.more()
        await settle(model)
        XCTAssertTrue(model.failed)
        XCTAssertEqual(model.results.map(\.id), [23, 22])
        model.more()
        await settle(model)
        XCTAssertEqual(calls, ["", "opaque:123", "opaque:123"])
        XCTAssertEqual(model.results.map(\.id), [23, 22, 21])
        XCTAssertFalse(model.hasMore)
        XCTAssertFalse(model.failed)
    }

    @MainActor func testLateCompletionCannotRestoreOldQueryOrClearedResults() async {
        var held: CheckedContinuation<Void, Never>?
        let model = TelegramSearch(chat: 9) { chat, query, _ in
            if query == "old" { await withCheckedContinuation { held = $0 } }
            return .init(hits: [.init(id: 1, chat: chat, sender: "You", preview: query, date: 4)], next: "")
        }
        for replacement in ["new", "  "] {
            model.search("old", debounce: false)
            for _ in 0..<1000 where held == nil { await Task.yield() }
            XCTAssertNotNil(held)
            model.search(replacement, debounce: false)
            await settle(model)
            held?.resume()
            held = nil
            await Task.yield()
            XCTAssertEqual(model.results.map(\.preview), replacement == "new" ? ["new"] : [])
        }
    }

    @MainActor func testEditsInvalidateBothDisplayedAndPendingPreviews() async {
        let model = TelegramSearch(chat: 8) { chat, _, cursor in
            .init(hits: [1, 2].map { .init(id: $0, chat: chat, sender: "You", preview: "old", date: 1) }, next: "next")
        }
        model.search("old", debounce: false)
        model.invalidate(1)
        await settle(model)
        XCTAssertEqual(model.results.map(\.id), [2])
        model.invalidate(2)
        model.more()
        await settle(model)
        XCTAssertTrue(model.results.isEmpty)
    }

    @MainActor func testFilteredPageAndWrongChat() async {
        let model = TelegramSearch(chat: 12) { _, _, offset in
            if offset.isEmpty { return .init(hits: [], next: "451") }
            return .init(hits: [.init(id: 42, chat: 13, sender: "Wrong", preview: "Text", date: 4)], next: "")
        }
        model.search("Text", debounce: false)
        await settle(model)
        XCTAssertTrue(model.hasMore)
        model.more()
        await settle(model)
        XCTAssertTrue(model.results.isEmpty)
        XCTAssertTrue(model.failed)
    }
}
