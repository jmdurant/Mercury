import XCTest
@testable import AgentCore

final class TalkStartupTests: XCTestCase {
    func testOverflowKeepsLastTwelveSecondsInOrderAndDrainsOnlyOnce() {
        for rate in [16000, 24000] {
            var buffer = EarlyLiveAudio(sampleRate: rate)
            let limit = rate * 2 * 12
            buffer.append(Data(repeating: 1, count: limit))
            buffer.append(Data(repeating: 2, count: 9622))
            buffer.append(Data(repeating: 3, count: 94))
            XCTAssertEqual(buffer.sampleCount, rate * 12)
            let chunks = buffer.takeChunks()
            XCTAssertTrue(chunks.allSatisfy { $0.count <= 9600 && $0.count.isMultiple(of: 2) })
            let expected = Data(repeating: 1, count: limit - 9716)
                + Data(repeating: 2, count: 9622) + Data(repeating: 3, count: 94)
            XCTAssertEqual(chunks.reduce(Data(), +), expected)
            XCTAssertEqual(buffer.sampleCount, 0)
            XCTAssertTrue(buffer.takeChunks().isEmpty)
        }
    }

    func testPartialChunkAndNewCaptureHaveIndependentSamples() {
        var buffer = EarlyLiveAudio()
        buffer.append(Data([0xff]))
        buffer.append(Data(repeating: 1, count: 9602))
        XCTAssertEqual(buffer.takeChunks().map(\.count), [9600, 2])
        buffer.append(Data([2, 3]))
        XCTAssertEqual(buffer.takeChunks(), [Data([2, 3])])
    }

    func testChimeIsRawMonoPCM16At24kHz() {
        XCTAssertEqual(TalkChime.pcm.count, 4 * (85 + 25) * 24 * 2)
        XCTAssertTrue(TalkChime.pcm.contains(where: { $0 != 0 }))
        XCTAssertTrue(TalkChime.pcm.suffix(25 * 24 * 2).allSatisfy { $0 == 0 })
    }
}
