import XCTest
@testable import AgentCore

final class TelegramHistoryTests: XCTestCase {
    struct Row: Identifiable {
        var id: Int64
        var chat: Int64 = 4
    }

    @MainActor func testInclusiveCursorShortBatchesAndOverlappingPages() async {
        var requests = [Int64]()
        let fetch: (Int64, Int) async throws -> [Row] = { cursor, _ in
            requests.append(cursor)
            switch cursor {
            case 0: return [Row(id: 9)]
            case 9: return [9, 8, 8, 7, 6].map { Row(id: $0) }
            case 7: return [7, 6, 5].map { Row(id: $0) }
            case 5: return [Row(id: 5)]
            default: XCTFail("Unexpected cursor"); return []
            }
        }
        let first = await TelegramHistory.read(chat: 4, before: 0, limit: 3, id: \Row.id, chatID: \.chat, fetch: fetch)
        XCTAssertEqual(first.rows.map(\.id), [7, 8, 9])
        XCTAssertFalse(first.exhausted)
        let next = await TelegramHistory.read(chat: 4, before: first.cursor, limit: 3, id: \Row.id, chatID: \.chat, fetch: fetch)
        XCTAssertEqual(next.rows.map(\.id), [5, 6])
        XCTAssertTrue(next.exhausted)
        XCTAssertEqual(requests, [0, 9, 7, 5])
        let live = first.rows + [Row(id: 10)]
        XCTAssertEqual(TelegramDelivery.merge(history: next.rows, live: live, retired: [6, 8]).map(\.id), [5, 7, 9, 10])
    }

    @MainActor func testFailureRetainsProgressAndRetryContinues() async {
        let page = await TelegramHistory.read(chat: 4, before: 0, limit: 40, id: \Row.id, chatID: \.chat) { cursor, _ in
            guard cursor == 0 else { throw URLError(.networkConnectionLost) }
            return [Row(id: 123)]
        }
        XCTAssertTrue(page.failed)
        XCTAssertFalse(page.exhausted)
        XCTAssertEqual(page.cursor, 123)
        XCTAssertEqual(page.rows.map(\.id), [123])
        let retry = await TelegramHistory.read(chat: 4, before: page.cursor, limit: 40, id: \Row.id, chatID: \.chat) { cursor, _ in
            cursor == 123 ? [Row(id: 122)] : []
        }
        XCTAssertEqual(retry.rows.map(\.id), [122])
        XCTAssertTrue(retry.exhausted)
        XCTAssertFalse(retry.failed)
    }

    @MainActor func testNeverImportsAnotherConversation() async {
        let page = await TelegramHistory.read(chat: 4, before: 10, limit: 10, id: \Row.id, chatID: \.chat) { _, _ in
            [Row(id: 9), Row(id: 8, chat: 5)]
        }
        XCTAssertTrue(page.failed)
        XCTAssertTrue(page.rows.isEmpty)
        XCTAssertEqual(page.cursor, 10)
    }

    @MainActor func testDeepHistoryAcrossWatchAndPhonePageSizes() async {
        for limit in [10, 40] {
            var cursor: Int64 = 0
            var all: [Int64] = []
            for _ in 0..<40 {
                let page = await TelegramHistory.read(chat: 4, before: cursor, limit: limit, id: \Row.id, chatID: \.chat) { key, size in
                    let first = key == 0 ? 161 : key
                    return (0..<size).map { first - Int64($0) }.filter { $0 > 0 }.map { Row(id: $0) }
                }
                all = page.rows.map(\.id) + all
                if page.exhausted { break }
                cursor = page.cursor
            }
            XCTAssertEqual(all, (1...161).map(Int64.init))
        }
    }
}
