import XCTest
@testable import AgentCore

final class SpokenTranscriptTests: XCTestCase {
    func testSplitsSentencesAndKeepsDecimals() {
        let sentences = SpokenTranscript.sentences("It is 3.5 degrees. Bring a coat! Want more?")
        XCTAssertEqual(sentences.map(\.text), ["It is 3.5 degrees.", "Bring a coat!", "Want more?"])
        XCTAssertEqual(sentences.last?.end, 43)
    }

    func testSplitsOnNewlinesAndClosingQuotes() {
        let sentences = SpokenTranscript.sentences("She said \"go.\" Then left\nNext line")
        XCTAssertEqual(sentences.map(\.text), ["She said \"go.\"", "Then left", "Next line"])
    }

    func testUnterminatedTextIsOneSentence() {
        XCTAssertEqual(SpokenTranscript.sentences("still streaming").map(\.text), ["still streaming"])
        XCTAssertTrue(SpokenTranscript.sentences("  ").isEmpty)
    }

    func testActiveIndexFollowsOffsetAndClampsToLast() {
        let sentences = SpokenTranscript.sentences("One two. Three four. Five.")
        XCTAssertEqual(SpokenTranscript.activeIndex(in: sentences, spokenCharacters: 0), 0)
        XCTAssertEqual(SpokenTranscript.activeIndex(in: sentences, spokenCharacters: 10), 1)
        XCTAssertEqual(SpokenTranscript.activeIndex(in: sentences, spokenCharacters: 500), 2)
        XCTAssertNil(SpokenTranscript.activeIndex(in: [], spokenCharacters: 3))
    }

    func testCharacterOffsetAfterWords() {
        let text = "Don't worry, it's 12 o'clock."
        XCTAssertEqual(SpokenTranscript.characterOffset(afterWords: 0, in: text), 0)
        XCTAssertEqual(SpokenTranscript.characterOffset(afterWords: 1, in: text), 6)
        XCTAssertEqual(SpokenTranscript.characterOffset(afterWords: 3, in: text), 18)
        XCTAssertEqual(SpokenTranscript.characterOffset(afterWords: 99, in: text), text.count)
        XCTAssertEqual(SpokenTranscript.wordCount(text), 5)
    }

    func testAudibleSecondsIgnoresSilence() {
        let silence = Data(count: 4800)
        XCTAssertEqual(SpokenTranscript.audibleSeconds(pcm16: silence, sampleRate: 24000), 0)
        var tone = Data()
        for index in 0..<2400 {
            var sample = Int16(index.isMultiple(of: 2) ? 8000 : -8000).littleEndian
            withUnsafeBytes(of: &sample) { tone.append(contentsOf: $0) }
        }
        XCTAssertEqual(SpokenTranscript.audibleSeconds(pcm16: tone, sampleRate: 24000), 0.1, accuracy: 0.0001)
    }
}
