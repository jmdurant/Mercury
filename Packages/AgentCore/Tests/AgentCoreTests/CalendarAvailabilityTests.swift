import XCTest
@testable import AgentCore

final class CalendarAvailabilityTests: XCTestCase {
    private func calendar(_ events: [(Int, Int, String)]) throws -> CalendarAvailability {
        let rows: [[String: Any]] = events.map { ["start": $0.0 * 60000, "end": $0.1 * 60000, "title": $0.2] }
        let data = try JSONSerialization.data(withJSONObject: ["now": 0, "zone": "UTC", "meetings": rows])
        return .read(String(decoding: data, as: UTF8.self))
    }

    func testEmptyDeniedAndFailedAreDifferent() throws {
        XCTAssertEqual(try calendar([]), .empty)
        XCTAssertEqual(CalendarAvailability.read("denied").nodeResponse["code"], "PERMISSION_DENIED")
        for raw in ["unavailable", "", "{}", "malformed"] {
            XCTAssertEqual(CalendarAvailability.read(raw).nodeResponse["code"], "UNAVAILABLE")
            XCTAssertNil(CalendarAvailability.read(raw).nodeResponse["summary"])
        }
    }

    func testAvailableUntilNextTimedEvent() throws {
        let next = try calendar([(70, 90, "Later"), (-10, 0, "Done"), (20, 30, "Planning")])
        XCTAssertTrue(next.message.hasPrefix("Free until "))
        XCTAssertTrue(next.message.hasSuffix("(Planning)"))
        XCTAssertEqual(next.nodeResponse["summary"], next.message)
    }

    func testOverlapsAndGaps() throws {
        let events = [(-15, 25, "Current"), (15, 45, "Overlap"), (16, 17, "Nested"), (59, 65, "Short gap")]
        let busy = try calendar(events)
        XCTAssertTrue(busy.message.hasPrefix("In meetings until "))
        let gap = try calendar(events + [(80, 90, "Next")])
        XCTAssertTrue(gap.message.hasSuffix(" for 15 min before Next"))
        XCTAssertFalse(gap.message.contains("Current"))
        XCTAssertTrue(try calendar([(0, 60, "Now")]).message.hasPrefix("Free after "))
    }
}
