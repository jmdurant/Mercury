import XCTest
@testable import AgentCore

final class MockWebSocketTransport: WebSocketTransport {
    var onOpen: (() -> Void)?
    var onText: ((String) -> Void)?
    var onData: ((Data) -> Void)?
    var onClose: ((String?) -> Void)?
    var onWaiting: ((String) -> Void)?

    var sent: [[String: Any]] = []
    var closed = false

    func connect(url: URL, headers: [(String, String)]) {}
    func sendData(_ data: Data) {}
    func close() { closed = true }

    func sendText(_ string: String) {
        if let obj = try? JSONSerialization.jsonObject(with: Data(string.utf8)) as? [String: Any] {
            sent.append(obj)
        }
    }

    func deliver(_ frame: [String: Any]) {
        let data = try! JSONSerialization.data(withJSONObject: frame)
        onText?(String(decoding: data, as: UTF8.self))
    }

    func reply(method: String, payload: [String: Any] = [:], error: String? = nil) {
        let request = sent.last { $0["method"] as? String == method }!
        var frame: [String: Any] = ["type": "res", "id": request["id"]!, "ok": error == nil]
        if let error { frame["error"] = ["message": error] }
        else { frame["payload"] = payload }
        deliver(frame)
    }

    func talkEvent(_ type: String, session: String = "relay-1", extra: [String: Any] = [:]) {
        var payload: [String: Any] = ["type": type, "relaySessionId": session]
        payload.merge(extra) { _, new in new }
        deliver(["type": "event", "event": "talk.event", "payload": payload])
    }

    func authenticate() {
        deliver(["type": "event", "event": "connect.challenge", "payload": ["nonce": "test-nonce"]])
        reply(method: "connect", payload: ["auth": ["deviceToken": "scoped-voice-token"]])
    }

    func createSession(model: String = "gpt-live-1", inputRate: Int = 24000, provider: String = "openai") {
        reply(method: "talk.session.create", payload: [
            "sessionId": "relay-1",
            "model": model,
            "provider": provider,
            "audio": [
                "inputEncoding": "pcm16",
                "inputSampleRateHz": inputRate,
                "outputEncoding": "pcm16",
                "outputSampleRateHz": 24000,
            ],
        ])
    }
}

final class OpenClawTalkRelayTests: XCTestCase {

    func testConversationRoutingAndRelease() throws {
        for (agent, key) in [("Nurse-Claw", "agent:nurse-claw:agentondemand-chat"), ("", "agentondemand-chat")] {
            let ws = MockWebSocketTransport()
            let relay = OpenClawTalkRelay(agentId: agent, model: nil, inConversation: true, client: ws) { _ in ["role": "operator"] }
            relay.start { _ in }
            ws.authenticate()
            let params = try XCTUnwrap(ws.sent.last?["params"] as? [String: Any])
            XCTAssertEqual(params["sessionKey"] as? String, key)
            ws.createSession()
            ws.talkEvent("ready")
            let before = ws.sent.count
            relay.finishInputTurn()
            XCTAssertEqual(ws.sent.count, before)
            relay.appendAudio(Data([0, 1]))
            relay.finishInputTurn()
            relay.finishInputTurn()
            XCTAssertEqual(ws.sent.count, before + 2)
            let tail = try XCTUnwrap(ws.sent.last?["params"] as? [String: Any])
            let raw = try XCTUnwrap(tail["audioBase64"] as? String)
            XCTAssertEqual(Data(base64Encoded: raw), Data(count: 48000))
            relay.close()
            ws.reply(method: "talk.session.close")
        }
    }

    func testTalkApprovalExplainsDeviceRequest() {
        let ws = MockWebSocketTransport()
        let relay = OpenClawTalkRelay(agentId: "main", model: nil, client: ws) { _ in ["role": "operator"] }
        var message = ""
        relay.onError = { message = $0 }
        relay.start { _ in }
        ws.deliver(["type": "event", "event": "connect.challenge", "payload": ["nonce": "test"]])
        ws.deliver(["type": "res", "id": ws.sent[0]["id"]!, "ok": false,
                    "error": ["details": ["code": "PAIRING_REQUIRED", "requestId": "talk-approval-id"]]])
        XCTAssertTrue(message.contains("openclaw devices approve talk-approval-id"))
        XCTAssertTrue(ws.closed)
        XCTAssertTrue(OpenClawPairing.instructions(requestId: "invalid id").hasSuffix("approve <requestId>."))
    }

    func testTalkSessionOrderingBargeInAndGracefulClose() {
        let ws = MockWebSocketTransport()
        let relay = OpenClawTalkRelay(agentId: "nurse", model: "gpt-live-1-codex", client: ws) { nonce in
            ["role": "operator", "scopes": ["operator.talk"], "nonce": nonce]
        }

        var readyCount = 0
        var audioFrames = 0
        var clearCount = 0
        var lastTranscript = ""
        var savedToken = ""
        var errors: [String] = []

        relay.onAuthenticated = { savedToken = $0 }
        relay.onReady = { contract in
            XCTAssertEqual(contract, .init(inputRate: 24000, outputRate: 24000, model: "gpt-live-1-codex"))
            readyCount += 1
        }
        relay.onAudio = { data in
            XCTAssertEqual(data.count, 4)
            audioFrames += 1
        }
        relay.onClear = { clearCount += 1 }
        relay.onTranscript = { _, text in lastTranscript = text }
        relay.onError = { errors.append($0) }

        relay.start { _ in }
        ws.talkEvent("ready")
        XCTAssertEqual(readyCount, 0, "Events before auth must be ignored")

        ws.authenticate()
        XCTAssertEqual(savedToken, "scoped-voice-token")
        let createParams = ws.sent.last?["params"] as? [String: Any]
        XCTAssertEqual(createParams?["sessionKey"] as? String, "agent:nurse:clawwatch-voice")
        XCTAssertEqual(createParams?["model"] as? String, "gpt-live-1-codex")

        // Ready racing ahead of create response
        ws.talkEvent("ready")
        ws.talkEvent("transcript", extra: ["role": "user", "text": "hello"])
        ws.createSession(model: "gpt-live-1-codex")
        XCTAssertEqual(readyCount, 1)
        XCTAssertEqual(lastTranscript, "hello")

        // Session isolation + turn barge-in retirement
        let pcm = Data([1, 0, 2, 0]).base64EncodedString()
        ws.talkEvent("audio", session: "wrong-session", extra: ["audioBase64": pcm, "talkEvent": ["turnId": "t0"]])
        XCTAssertEqual(audioFrames, 0)

        ws.talkEvent("audio", extra: ["audioBase64": pcm, "talkEvent": ["turnId": "t1"]])
        ws.talkEvent("audio", extra: ["audioBase64": pcm, "talkEvent": ["turnId": "t2"]])
        ws.talkEvent("clear", extra: ["talkEvent": ["turnId": "t1"]])
        XCTAssertEqual(clearCount, 1, "Stale clear for retired turn must not interrupt t2")

        ws.talkEvent("clear", extra: ["talkEvent": ["turnId": "t2"]])
        ws.talkEvent("audio", extra: ["audioBase64": pcm, "talkEvent": ["turnId": "t2"]])
        XCTAssertEqual(audioFrames, 2)
        XCTAssertEqual(clearCount, 2)

        // Upload & graceful close
        relay.appendAudio(Data([1, 0, 2, 0]))
        XCTAssertEqual(ws.sent.last?["method"] as? String, "talk.session.appendAudio")
        ws.reply(method: "talk.session.appendAudio", payload: ["ok": true])

        relay.close()
        XCTAssertFalse(ws.closed)
        XCTAssertEqual(ws.sent.last?["method"] as? String, "talk.session.close")
        ws.reply(method: "talk.session.close", payload: ["ok": true])
        XCTAssertTrue(ws.closed)
        XCTAssertTrue(errors.isEmpty)
    }

    func testRejectsUnsupportedModelAndAudioRate() {
        for (model, rate) in [("gpt-realtime-2.1", 24000), ("gpt-live-1", 16000)] {
            let ws = MockWebSocketTransport()
            let relay = OpenClawTalkRelay(agentId: "nurse", model: nil, client: ws) { _ in [:] }
            var rejected = false
            relay.onError = { _ in rejected = true }
            relay.onReady = { _ in XCTFail("Unsupported contract must not become ready") }
            relay.start { _ in }
            ws.authenticate()
            ws.createSession(model: model, inputRate: rate)
            XCTAssertTrue(rejected)
            ws.reply(method: "talk.session.close", payload: ["ok": true])
        }
    }

    func testOpenAIProviderRefusesClientToolCalls() {
        let ws = MockWebSocketTransport()
        let relay = OpenClawTalkRelay(agentId: "main", model: nil, client: ws) { _ in [:] }
        var failed = ""
        relay.onError = { failed = $0 }
        relay.start { _ in }
        ws.authenticate()
        XCTAssertEqual((ws.sent.last?["params"] as? [String: Any])?["provider"] as? String, "openai")
        ws.createSession()
        ws.talkEvent("ready")
        ws.talkEvent("toolCall", extra: ["callId": "c1", "name": "openclaw_agent_consult", "args": ["question": "hi"]])
        XCTAssertTrue(failed.contains("client-owned voice tools"))
        XCTAssertFalse(ws.sent.contains { $0["method"] as? String == "talk.client.toolCall" })
    }

    func testLocalProviderRunsAgentConsultAndSubmitsAnswer() {
        let ws = MockWebSocketTransport()
        let relay = OpenClawTalkRelay(agentId: "main", model: nil, provider: "rc-voice", client: ws) { _ in [:] }
        var contractModel = ""
        var errors: [String] = []
        relay.onReady = { contractModel = $0.model }
        relay.onError = { errors.append($0) }
        relay.start { _ in }
        ws.authenticate()
        XCTAssertEqual((ws.sent.last?["params"] as? [String: Any])?["provider"] as? String, "rc-voice")
        ws.createSession(model: "nemotron-voicechat-11b", provider: "rc-voice")
        ws.talkEvent("ready")
        XCTAssertEqual(contractModel, "nemotron-voicechat-11b", "Local providers are not limited to GPT-Live models")

        ws.talkEvent("toolCall", extra: ["callId": "talk-1", "name": "openclaw_agent_consult",
                                         "args": ["question": "weather today", "responseStyle": "spoken"]])
        ws.talkEvent("toolCall", extra: ["callId": "talk-1", "name": "openclaw_agent_consult",
                                         "args": ["question": "weather today"]])
        let starts = ws.sent.filter { $0["method"] as? String == "talk.client.toolCall" }
        XCTAssertEqual(starts.count, 1, "A repeated tool call event must not start a second run")
        let params = starts[0]["params"] as? [String: Any]
        XCTAssertEqual(params?["sessionKey"] as? String, "agent:main:clawwatch-voice")
        XCTAssertEqual(params?["relaySessionId"] as? String, "relay-1")
        XCTAssertEqual(params?["callId"] as? String, "talk-1")
        XCTAssertEqual((params?["args"] as? [String: Any])?["question"] as? String, "weather today")
        ws.reply(method: "talk.client.toolCall", payload: ["runId": "run-7", "idempotencyKey": "k",
                                                           "agentId": "main", "agentSessionKey": "agent:main:clawwatch-voice"])

        // Other runs and progress events do not answer the call.
        ws.deliver(["type": "event", "event": "chat", "payload": ["runId": "run-other", "state": "final",
                    "message": ["content": [["type": "text", "text": "not this one"]]]]])
        ws.deliver(["type": "event", "event": "chat", "payload": ["runId": "run-7", "state": "delta",
                    "message": ["content": [["type": "text", "text": "Let me check"]]]]])
        XCTAssertFalse(ws.sent.contains { $0["method"] as? String == "talk.session.submitToolResult" })

        ws.deliver(["type": "event", "event": "chat", "payload": ["runId": "run-7", "state": "final",
                    "message": ["role": "assistant", "content": [["type": "text", "text": "Sunny and 44 degrees."]]]]])
        let submit = ws.sent.last
        XCTAssertEqual(submit?["method"] as? String, "talk.session.submitToolResult")
        let submitted = submit?["params"] as? [String: Any]
        XCTAssertEqual(submitted?["sessionId"] as? String, "relay-1")
        XCTAssertEqual(submitted?["callId"] as? String, "talk-1")
        XCTAssertEqual((submitted?["result"] as? [String: Any])?["result"] as? String, "Sunny and 44 degrees.")
        ws.talkEvent("toolCall", extra: ["callId": "talk-1", "name": "openclaw_agent_consult",
                                         "args": ["question": "weather today"]])
        XCTAssertEqual(ws.sent.filter { $0["method"] as? String == "talk.client.toolCall" }.count, 1,
                       "Replaying the completed call must not start another agent run")
        ws.talkEvent("toolCall", extra: ["callId": "talk-2", "name": "openclaw_agent_consult",
                                         "args": ["question": "weather today"]])
        XCTAssertEqual(ws.sent.filter { $0["method"] as? String == "talk.client.toolCall" }.count, 2,
                       "The caller can ask the same question again")
        XCTAssertTrue(errors.isEmpty)
    }

    func testLocalProviderReportsFailedRunsAndRefusesOtherTools() {
        let ws = MockWebSocketTransport()
        let relay = OpenClawTalkRelay(agentId: "main", model: nil, provider: "rc-voice", client: ws) { _ in [:] }
        relay.start { _ in }
        ws.authenticate()
        ws.createSession(model: "nemotron-voicechat-11b", provider: "rc-voice")
        ws.talkEvent("ready")

        ws.talkEvent("toolCall", extra: ["callId": "x", "name": "shell_exec", "args": ["cmd": "ls"]])
        XCTAssertFalse(ws.sent.contains { $0["method"] as? String == "talk.client.toolCall" })
        let refused = ws.sent.last?["params"] as? [String: Any]
        XCTAssertEqual(refused?["callId"] as? String, "x")
        XCTAssertNotNil((refused?["result"] as? [String: Any])?["error"])

        ws.talkEvent("toolCall", extra: ["callId": "c2", "name": "openclaw_agent_consult", "args": ["question": "q"]])
        ws.reply(method: "talk.client.toolCall", payload: ["runId": "run-9"])
        ws.deliver(["type": "event", "event": "chat", "payload": ["runId": "run-9", "state": "error",
                                                                  "errorMessage": "model offline"]])
        let failed = ws.sent.last?["params"] as? [String: Any]
        XCTAssertEqual(failed?["callId"] as? String, "c2")
        XCTAssertEqual((failed?["result"] as? [String: Any])?["error"] as? String, "model offline")

        ws.talkEvent("toolCall", extra: ["callId": "c3", "name": "openclaw_agent_consult", "args": ["question": "q"]])
        ws.reply(method: "talk.client.toolCall", payload: [:], error: "agent busy")
        let rejected = ws.sent.last?["params"] as? [String: Any]
        XCTAssertEqual(rejected?["callId"] as? String, "c3")
        XCTAssertEqual((rejected?["result"] as? [String: Any])?["error"] as? String, "agent busy")
    }

    func testMessageText() {
        XCTAssertEqual(OpenClawTalkRelay.messageText(" hi "), "hi")
        XCTAssertEqual(OpenClawTalkRelay.messageText(["text": "plain"]), "plain")
        XCTAssertEqual(OpenClawTalkRelay.messageText(["content": [["type": "text", "text": "a"],
                                                                  ["type": "toolCall", "name": "x"],
                                                                  ["type": "text", "text": "b"]]]), "a\n\nb")
        XCTAssertEqual(OpenClawTalkRelay.messageText(nil), "")
    }

    func testUploadBackpressureFailsCleanly() {
        let ws = MockWebSocketTransport()
        let relay = OpenClawTalkRelay(agentId: "nurse", model: nil, client: ws) { _ in [:] }
        var failed = false
        relay.onError = { _ in failed = true }
        relay.start { _ in }
        ws.authenticate()
        ws.createSession()
        ws.talkEvent("ready")
        // Four requests go out; the rest queues until about 15 s of audio is waiting.
        for _ in 0..<18 { relay.appendAudio(Data(count: 48000)) }
        XCTAssertFalse(failed)
        for _ in 0..<2 { relay.appendAudio(Data(count: 48000)) }
        XCTAssertTrue(failed)
        ws.reply(method: "talk.session.close", payload: ["ok": true])
    }

    func testSlowUploadsBatchQueuedAudio() {
        let ws = MockWebSocketTransport()
        let relay = OpenClawTalkRelay(agentId: "nurse", model: nil, client: ws) { _ in [:] }
        var failed = false
        relay.onError = { _ in failed = true }
        relay.start { _ in }
        ws.authenticate()
        ws.createSession()
        ws.talkEvent("ready")
        func appends() -> [[String: Any]] { ws.sent.filter { $0["method"] as? String == "talk.session.appendAudio" } }
        // Small microphone buffers: four go out at once, the rest wait in order.
        for i in 0..<100 { relay.appendAudio(Data([UInt8(i), 0])) }
        XCTAssertFalse(failed)
        XCTAssertEqual(appends().count, 4)
        ws.reply(method: "talk.session.appendAudio", payload: ["ok": true])
        let batches = appends()
        XCTAssertEqual(batches.count, 5)
        let params = batches[4]["params"] as? [String: Any]
        let audio = Data(base64Encoded: params?["audioBase64"] as? String ?? "") ?? Data()
        XCTAssertEqual(audio.count, 96 * 2)
        XCTAssertEqual(audio.first, 4)
        XCTAssertEqual(audio[audio.startIndex + 190], 99)
        let first = (batches[0]["params"] as? [String: Any])?["timestamp"] as? Double ?? -1
        let fifth = params?["timestamp"] as? Double ?? -1
        XCTAssertEqual(fifth - first, 4 * 1000 / 24000, accuracy: 0.001)
        XCTAssertFalse(failed)
    }

    #if canImport(Network)
    func testWSClientRejectsInvalidURLs() {
        for bad in ["http://localhost", "ws://localhost:0", "ws://localhost:65536"] {
            let client = WSClient()
            var closed = false
            client.onClose = { _ in closed = true }
            client.connect(url: URL(string: bad)!)
            XCTAssertTrue(closed, "Expected rejection for \(bad)")
        }
    }
    #endif
}
