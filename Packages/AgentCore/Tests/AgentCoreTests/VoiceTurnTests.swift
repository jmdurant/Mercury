import XCTest
@testable import AgentCore

final class VoiceTurnTests: XCTestCase {
    private func turn() -> VoiceTurn {
        let suite = "voice-turn." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return VoiceTurn(defaults: defaults)
    }

    func testTapHoldCancelAndManualSend() {
        let t = turn()
        XCTAssertFalse(t.autoSend)
        XCTAssertEqual(t.lift(after: 0.2), .keepListening)
        XCTAssertTrue(t.latched)
        let audio = Data(repeating: 7, count: 32000)
        XCTAssertEqual(t.capture(audio, rms: 0.1, sampleRate: 16000), .keepListening)
        XCTAssertEqual(t.capture(Data(count: 64000), rms: 0, sampleRate: 16000), .keepListening)
        t.reset()
        t.submit(to: nil) { _ in XCTFail("Cancelled audio was sent") }
        t.autoSend = true
        XCTAssertEqual(t.capture(audio, rms: 0.1, sampleRate: 16000), .keepListening)
        XCTAssertEqual(t.capture(Data(count: 64000), rms: 0, sampleRate: 16000), .keepListening)
        XCTAssertEqual(t.lift(after: 0.35), .send)
        var frames: [Data] = []
        t.submit(to: nil) { frames.append($0) }
        XCTAssertEqual(frames, [audio, ConversationInput.silence(sampleRate: 16000)])
        XCTAssertFalse(t.latched)
    }

    func testAutoSendRequiresSpeechThenPause() {
        for rate in [16000, 24000] {
            let t = turn()
            t.autoSend = true
            XCTAssertEqual(t.lift(after: 0.08), .keepListening)
            let frame = Data(count: rate / 5) // 100 ms
            for _ in 0..<17 { XCTAssertEqual(t.capture(frame, rms: 0.001, sampleRate: rate), .keepListening) }
            for _ in 0..<5 { XCTAssertEqual(t.capture(frame, rms: 0.05, sampleRate: rate), .keepListening) }
            for _ in 0..<14 { XCTAssertEqual(t.capture(frame, rms: 0, sampleRate: rate), .keepListening) }
            XCTAssertEqual(t.capture(frame, rms: 0.05, sampleRate: rate), .keepListening)
            for _ in 0..<14 { XCTAssertEqual(t.capture(frame, rms: 0, sampleRate: rate), .keepListening) }
            XCTAssertEqual(t.capture(frame, rms: 0, sampleRate: rate), .send)
        }
    }

    func testNoiseBurstsAndQuietSpeech() {
        let t = turn()
        t.autoSend = true
        XCTAssertEqual(t.lift(after: 0.09), .keepListening)
        let frame = Data(count: 1920) // 40 ms
        for frameIndex in 0..<100 {
            let rms = frameIndex % 6 == 0 ? 0.09 : 0.0007
            XCTAssertEqual(t.capture(frame, rms: rms, sampleRate: 24000), .keepListening)
        }
        for _ in 0..<14 { XCTAssertEqual(t.capture(frame, rms: 0.006, sampleRate: 24000), .keepListening) }
        for _ in 0..<37 { XCTAssertEqual(t.capture(frame, rms: 0.0007, sampleRate: 24000), .keepListening) }
        XCTAssertEqual(t.capture(frame, rms: 0.0007, sampleRate: 24000), .send)
    }

    func testRecordingTimeoutsDoNotSubmit() {
        let t = turn()
        t.autoSend = true
        _ = t.lift(after: 0.12)
        let quiet = Data(count: 32000)
        for _ in 0..<9 { XCTAssertEqual(t.capture(quiet, rms: 0, sampleRate: 16000), .keepListening) }
        XCTAssertEqual(t.capture(quiet, rms: 0, sampleRate: 16000), .noSpeech)
        t.reset()
        for _ in 0..<60 { XCTAssertEqual(t.capture(quiet, rms: 0, sampleRate: 16000), .keepListening) }
        XCTAssertEqual(t.capture(quiet, rms: 0, sampleRate: 16000), .tooLong)
        t.reset()
        t.submit(to: nil) { _ in XCTFail("A discarded turn was sent") }
    }

    func testBufferedTurnUsesBackpressureAndFinishesOnce() {
        let ws = MockWebSocketTransport()
        let relay = OpenClawTalkRelay(agentId: "studio", model: nil, inConversation: true, client: ws) { _ in ["role": "operator"] }
        relay.start { _ in }
        ws.authenticate()
        ws.createSession()
        ws.talkEvent("ready")
        let t = turn()
        let n = ws.sent.count
        for _ in 0..<4 {
            XCTAssertEqual(t.capture(Data(repeating: 1, count: 48000), rms: 0.35, sampleRate: 24000), .keepListening)
        }
        XCTAssertEqual(ws.sent.count, n)
        t.submit(to: relay) { _ in XCTFail("Unexpected custom transport") }
        for i in 1...4 {
            XCTAssertTrue(t.sending)
            XCTAssertEqual(ws.sent.count, n + i)
            ws.reply(method: "talk.session.appendAudio")
        }
        XCTAssertFalse(t.sending)
        XCTAssertEqual(ws.sent.count, n + 5)
        let tail = ws.sent.last?["params"] as? [String: Any]
        XCTAssertEqual(tail?["audioBase64"] as? String, Data(count: 48000).base64EncodedString())
        relay.close()
        ws.reply(method: "talk.session.close")
    }
}
