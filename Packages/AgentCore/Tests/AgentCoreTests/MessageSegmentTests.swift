import XCTest
@testable import AgentCore

final class MessageSegmentTests: XCTestCase {
    func testFencesKeepIndentationAndStreamingTail() {
        let input = "Intro\r\n```swift\r\n  f()\r\n\r\n  g()\r\n```\r\nNext\r\n```\r\npartial"
        XCTAssertEqual(MessageSegment.parse(input), [.prose(id: 0, text: "Intro"),
            .code(id: 1, language: "swift", code: "  f()\n\n  g()"),
            .prose(id: 2, text: "Next"), .code(id: 3, language: "", code: "partial")])
    }

    func testNativeBlocksUseUTF16AndKeepRawCode() throws {
        let blocks = try JSONDecoder().decode([MessageSegment.Preformatted].self,
            from: Data(#"[{"offset":7,"length":3,"language":""},{"offset":3,"length":3,"language":"sh"}]"#.utf8))
        XCTAssertEqual(MessageSegment.parse("🙂 abc ```!", blocks: blocks), [
            .prose(id: 0, text: "🙂 "), .code(id: 1, language: "sh", code: "abc"),
            .prose(id: 2, text: " "), .code(id: 3, language: "", code: "```"), .prose(id: 4, text: "!")])
    }

    func testMalformedRangesPreserveWholeMessage() {
        let text = "🙂 text"
        for ranges: [MessageSegment.Preformatted] in [
            [.init(offset: 1, length: 1, language: "")],
            [.init(offset: 2, length: Int.max, language: "")],
            [.init(offset: 2, length: 3, language: ""), .init(offset: 3, length: 2, language: "")]
        ] {
            XCTAssertEqual(MessageSegment.parse(text, blocks: ranges), [.prose(id: 0, text: text)])
        }
    }
}
