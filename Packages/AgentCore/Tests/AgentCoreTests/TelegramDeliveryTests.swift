import XCTest
@testable import AgentCore

final class TelegramDeliveryTests: XCTestCase {
    struct Row: Identifiable, Equatable {
        let id: Int64
        var failed = false
    }

    func testResultBeforeHistoryWinsAgainstStaleCopies() {
        var rows: [Row] = []
        var retired: Set<Int64> = []
        let failed = Row(id: 12, failed: true)
        TelegramDelivery.apply(failed, replacing: 10, rows: &rows, retired: &retired)
        XCTAssertTrue(retired.contains(10))
        let history = [Row(id: 1), Row(id: 10), Row(id: 12), Row(id: 1)]
        XCTAssertEqual(TelegramDelivery.merge(history: history, live: rows, retired: retired), [Row(id: 1), failed])
    }

    func testRepeatedResultReplacesBothRowsOnce() {
        var rows = [Row(id: 5), Row(id: 10), Row(id: 12), Row(id: 13)]
        var retired: Set<Int64> = []
        for _ in 0..<2 {
            TelegramDelivery.apply(Row(id: 12), replacing: 10, rows: &rows, retired: &retired)
        }
        XCTAssertEqual(rows.map(\.id), [5, 12, 13])
    }

    func testLateResultCannotRestoreDeletedOrSupersededMessage() {
        var rows = [Row(id: 10)]
        var retired: Set<Int64> = [12]
        TelegramDelivery.apply(Row(id: 12), replacing: 10, rows: &rows, retired: &retired)
        XCTAssertTrue(rows.isEmpty)
        TelegramDelivery.apply(Row(id: 15), replacing: 15, rows: &rows, retired: &retired)
        XCTAssertEqual(rows, [Row(id: 15)])
        XCTAssertFalse(retired.contains(15))
    }
}
