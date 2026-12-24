import XCTest
@testable import AgentCore

final class TelegramInlineButtonTests: XCTestCase {
    func testOriginalPositionAndIdentitySurviveFiltering() throws {
        let wire = #"""
        [[{"row":0,"column":2,"label":"View","key":"one"}],
         [{"row":2,"column":0,"label":"View","key":"two"},
          {"row":2,"column":1,"label":"View","key":"two"}]]
        """#
        let rows = try JSONDecoder().decode([[TelegramInlineButton]].self, from: Data(wire.utf8))
        XCTAssertEqual(rows[0][0].column, 2)
        XCTAssertEqual(rows[1][0].row, 2)
        XCTAssertEqual(Set(rows.flatMap { $0 }).count, 3)
        let edited = TelegramInlineButton(row: 2, column: 0, label: "View", key: "new")
        XCTAssertFalse(rows[1].contains(edited))
    }

    func testMissingButtonIdentityIsRejected() {
        let incomplete = #"{"row":0,"column":0,"label":"View"}"#
        XCTAssertThrowsError(try JSONDecoder().decode(TelegramInlineButton.self, from: Data(incomplete.utf8)))
    }
}
