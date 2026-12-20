import XCTest
@testable import AgentCore

final class LocalLiveInputTests: XCTestCase {
    private func pcm(_ ms: Int, _ amplitude: Int16 = 0) -> Data {
        Array(repeating: amplitude.littleEndian, count: 24 * ms).withUnsafeBytes { Data($0) }
    }

    private func audio(_ events: [LocalLiveInput.Event]) -> Data {
        events.reduce(into: Data()) { data, event in
            if case .audio(let frame) = event { data.append(frame) }
        }
    }

    func testKeepsOnsetAndBriefPauseAcrossUnevenPackets() {
        let first = pcm(600, 2400), second = pcm(600, 3600)
        let samples = pcm(700) + first + pcm(1000) + second + pcm(1600)
        let expected = pcm(160) + first + pcm(240) + second + pcm(240)
        for size in [samples.count, 960, 2048, 1214] {
            var input = LocalLiveInput()
            let events = stride(from: 0, to: samples.count, by: size).flatMap { i in
                input.capture(samples.subdata(in: i..<min(samples.count, i + size)))
            }
            XCTAssertEqual(audio(events), expected)
            XCTAssertEqual(events.filter { $0 == .finish }.count, 1)
            XCTAssertEqual(events.last, .finish)
            XCTAssertFalse(events.contains(.interrupt))
        }
    }

    func testQuietAndTransientDoNotStartSpeech() {
        var input = LocalLiveInput()
        XCTAssertEqual(input.capture(pcm(3000, 32) + pcm(60, 32000) + pcm(2000)), [])
        XCTAssertFalse(input.capture(pcm(320, 1200)).isEmpty)
        XCTAssertFalse(input.capture(pcm(1260)).contains(.finish))
        XCTAssertEqual(input.capture(pcm(20)), [.finish])
        XCTAssertEqual(input.capture(pcm(2000)), [])
    }

    func testEchoAndBriefSpeakerPeakAreHeldButInterruptionKeepsOnset() {
        var input = LocalLiveInput()
        input.playbackStarted()
        XCTAssertEqual(input.capture(pcm(800, 1100) + pcm(140, 12000) + pcm(60)), [])
        let correction = pcm(480, 4300)
        let events = input.capture(correction)
        XCTAssertEqual(events.first, .interrupt)
        XCTAssertEqual(audio(events), correction)
        input.playbackStarted() // audio already in transit
        XCTAssertFalse(input.capture(pcm(300, 4300)).contains(.interrupt))
        input.playbackEnded()
        XCTAssertEqual(input.capture(pcm(1500)).last, .finish)
    }

    func testShortReplyAfterPlaybackSurvivesDelayedMark() {
        var input = LocalLiveInput()
        input.playbackStarted()
        XCTAssertEqual(input.capture(pcm(400, 900)), [])
        input.playbackEnded()
        let reply = pcm(320, 1800)
        XCTAssertEqual(input.capture(reply), [])
        input.acknowledgingPlayback()
        XCTAssertEqual(input.capture(pcm(360)), [])
        let events = input.capture(pcm(920))
        XCTAssertEqual(audio(events), reply + pcm(240))
        XCTAssertEqual(events.last, .finish)
    }

    func testInterruptionPreservesQuieterConsonantsAndBriefSyllableDips() {
        var input = LocalLiveInput()
        input.playbackStarted()
        XCTAssertEqual(input.capture(pcm(1000, 980)), [])
        let word = pcm(20, 700) + pcm(100, 1550) + pcm(20, 400) + pcm(100, 1650)
        let events = input.capture(word)
        XCTAssertEqual(events.first, .interrupt)
        XCTAssertEqual(audio(events).suffix(word.count), word)
    }

    func testPlaybackStartingMidCaptureCannotInterruptOnSilence() {
        var input = LocalLiveInput()
        _ = input.capture(pcm(320, 4000))
        input.playbackStarted()
        XCTAssertEqual(input.capture(pcm(1000)), [])
        input.playbackEnded()
        XCTAssertEqual(input.capture(pcm(1280)).last, .finish)
    }

    func testFadingEchoDoesNotBecomeASecondTurn() {
        var input = LocalLiveInput()
        input.playbackStarted()
        input.playbackEnded()
        XCTAssertEqual(input.capture(pcm(300, 420) + pcm(1600)), [])
    }

    func testCorrectingAPendingConsultCancelsOnlyThatTurn() {
        for runStarted in [true, false] {
            let (ws, relay) = session()
            let turn = ["turnId": "pending"]
            ws.talkEvent("audio", extra: ["audioBase64": "AQE=", "talkEvent": turn])
            ws.talkEvent("transcript", extra: ["role": "user", "text": "yesterday", "talkEvent": turn])
            let tool: [String: Any] = ["callId": "old", "name": "openclaw_agent_consult",
                                        "args": ["question": "yesterday"], "talkEvent": turn]
            ws.talkEvent("toolCall", extra: tool)
            if runStarted { ws.reply(method: "talk.client.toolCall", payload: ["runId": "late"]) }
            ws.talkEvent("mark", extra: ["markName": "rc-live-v1-1"])
            relay.playbackDrained()
            let before = ws.sent.count
            relay.appendLiveAudio(pcm(120, 4000) + pcm(500))
            XCTAssertEqual(ws.sent.count, before, "A short noise cannot cancel an agent run")
            relay.appendLiveAudio(pcm(260, 2200))
            XCTAssertEqual(ws.sent.dropFirst(before).compactMap { $0["method"] as? String },
                           ["talk.session.cancelOutput", "talk.session.appendAudio"])
            if !runStarted { ws.reply(method: "talk.client.toolCall", payload: ["runId": "late"]) }
            ws.deliver(["type": "event", "event": "chat", "payload": ["runId": "late", "state": "final",
                        "message": ["text": "superseded"]]])
            ws.talkEvent("toolCall", extra: tool)
            XCTAssertEqual(ws.sent.filter { $0["method"] as? String == "talk.client.toolCall" }.count, 1)
            XCTAssertFalse(ws.sent.contains { $0["method"] as? String == "talk.session.submitToolResult" })
            relay.close()
            ws.reply(method: "talk.session.close")
        }
    }

    private func session(_ provider: String = "rc-voice", filtered: Bool = true) -> (MockWebSocketTransport, OpenClawTalkRelay) {
        let ws = MockWebSocketTransport()
        let relay = OpenClawTalkRelay(agentId: "main", model: nil, provider: provider, client: ws) { _ in [:] }
        relay.setLocalLive(filtered)
        relay.start { _ in }
        ws.authenticate()
        ws.createSession(model: provider == "openai" ? "gpt-live-1" : "nemotron", provider: provider)
        ws.talkEvent("ready")
        return (ws, relay)
    }

    func testMarkOrdersBothSidesOfSlowUpload() {
        let (ws, relay) = session()
        let upload = "talk.session.appendAudio", mark = "talk.session.acknowledgeMark"
        for _ in 0..<5 { relay.appendAudio(pcm(100, 1200)) }
        let pending = ws.sent.filter { $0["method"] as? String == upload }
        XCTAssertEqual(pending.count, 4)
        relay.acknowledgeMark("played-1")
        relay.appendAudio(pcm(100, 800))
        for request in pending.reversed() {
            ws.deliver(["type": "res", "id": request["id"]!, "ok": true, "payload": [:]])
        }
        XCTAssertEqual(ws.sent.filter { $0["method"] as? String == upload }.count, 5)
        XCTAssertFalse(ws.sent.contains { $0["method"] as? String == mark })
        ws.reply(method: upload)
        XCTAssertEqual(ws.sent.last?["method"] as? String, mark)
        ws.reply(method: mark)
        XCTAssertEqual(ws.sent.last?["method"] as? String, upload)
        relay.close()
        ws.reply(method: "talk.session.close")
    }

    func testFilteredLiveOnlyForLocalHandsFree() {
        for (provider, enabled) in [("openai", true), ("rc-voice", false), ("rc-voice", true)] {
            let (ws, relay) = session(provider, filtered: enabled)
            var changes: [Bool] = []
            relay.onThinking = { changes.append($0) }
            let before = ws.sent.count
            relay.appendLiveAudio(pcm(100))
            let filtered = provider == "rc-voice" && enabled
            XCTAssertEqual(ws.sent.count, before + (filtered ? 0 : 1))
            relay.appendLiveAudio(pcm(320, 2400) + pcm(1280))
            XCTAssertEqual(changes, filtered ? [true] : [])
            if filtered {
                let params = ws.sent.last?["params"] as? [String: Any]
                XCTAssertEqual(params?["audioBase64"] as? String, pcm(1000).base64EncodedString())
                ws.talkEvent("transcript", extra: ["role": "assistant", "text": "Answer"])
                XCTAssertEqual(changes, [true, false])
                relay.setLocalLive(false)
                let count = ws.sent.count
                relay.appendLiveAudio(pcm(60))
                XCTAssertEqual(ws.sent.count, count + 1)
            }
            relay.close()
            ws.reply(method: "talk.session.close")
        }
    }

    func testOnlyCapableServerGetsExplicitCancellationBeforeNewAudio() {
        for capable in [true, false] {
            let (ws, relay) = session()
            let answer: [String: Any] = ["audioBase64": "AQE=", "talkEvent": ["turnId": "one"]]
            var audio = 0, clears = 0
            relay.onAudio = { _ in audio += 1 }
            relay.onClear = { clears += 1 }
            ws.talkEvent("audio", extra: answer)
            ws.talkEvent("mark", extra: ["markName": capable ? "rc-live-v1-1" : "talk-1"])
            let before = ws.sent.count
            relay.appendLiveAudio(pcm(480, 4500))
            let methods = ws.sent.dropFirst(before).compactMap { $0["method"] as? String }
            XCTAssertEqual(methods, capable ? ["talk.session.cancelOutput", "talk.session.appendAudio"] : ["talk.session.appendAudio"])
            if capable {
                let params = ws.sent[before]["params"] as? [String: Any]
                XCTAssertEqual(params?["turnId"] as? String, "one")
                XCTAssertEqual(params?["reason"] as? String, "barge-in")
                ws.talkEvent("audio", extra: answer)
                XCTAssertEqual(audio, 1, "Late cancelled PCM must stay retired")
            }
            XCTAssertEqual(clears, capable ? 1 : 0)
            relay.close()
            ws.reply(method: "talk.session.close")
        }
    }
}
