import Foundation
import CryptoKit

extension AgentRegression {
    @MainActor static func reply(_ client: WSClient, method: String,
                                 payload: [String: Any] = [:], error: String? = nil) {
        let request = client.sent.last { $0["method"] as? String == method }!
        var frame: [String: Any] = ["type": "res", "id": request["id"]!, "ok": error == nil]
        if let error { frame["error"] = ["message": error] }
        else { frame["payload"] = payload }
        client.frame(frame)
    }

    @MainActor static func talkEvent(_ client: WSClient, _ type: String,
                                     session: String = "relay-1", extra: [String: Any] = [:]) {
        var payload: [String: Any] = ["type": type, "relaySessionId": session]
        payload.merge(extra) { _, new in new }
        client.frame(["type": "event", "event": "talk.event", "payload": payload])
    }

    @MainActor static func talkSession(_ client: WSClient, model: String = "gpt-live-1",
                                       inputRate: Int = 24000) {
        reply(client, method: "talk.session.create", payload: [
            "sessionId": "relay-1", "model": model, "provider": "openai",
            "audio": ["inputEncoding": "pcm16", "inputSampleRateHz": inputRate,
                      "outputEncoding": "pcm16", "outputSampleRateHz": 24000],
        ])
    }

    @MainActor static func authenticateTalk(_ client: WSClient) {
        client.frame(["type": "event", "event": "connect.challenge", "payload": ["nonce": "talk-test"]])
        reply(client, method: "connect", payload: ["auth": ["deviceToken": "scoped-voice-test"]])
    }

    @MainActor static func testTalk() {
        let node = OpenClawNodeService.shared
        node.gatewayURL = "wss://gateway.test/route"
        node.remoteURL = ""
        node.token = "MASTER_TEST_ONLY"
        node.deviceToken = "NODE_TEST_ONLY"
        node.resetVoiceAccess()
        let params = node.voiceConnectParameters(nonce: "proof", credential: "MASTER_TEST_ONLY", authField: "token")!
        check(params["role"] as? String == "operator", "Talk must use operator role")
        check(params["scopes"] as? [String] == ["operator.talk"], "Talk requests only its own scope")
        let device = params["device"] as! [String: Any]
        let clientInfo = params["client"] as! [String: Any]
        func decode(_ value: String) -> Data {
            var text = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            while text.count % 4 != 0 { text += "=" }
            return Data(base64Encoded: text)!
        }
        let proof = ["v3", device["id"] as! String, clientInfo["id"] as! String,
                     "ui", "operator", "operator.talk", String(device["signedAt"] as! Int64),
                     "MASTER_TEST_ONLY", "proof", "ios", "iphone"].joined(separator: "|")
        let key = try! Curve25519.Signing.PublicKey(rawRepresentation: decode(device["publicKey"] as! String))
        check(key.isValidSignature(decode(device["signature"] as! String), for: Data(proof.utf8)), "Talk signature covers role, scope, token and challenge")
        check(node.voiceCredential()?.value == "MASTER_TEST_ONLY", "Do not use a node-role device token for Talk")
        node.saveVoiceToken("VOICE_TEST_ONLY", gatewayIdentity: node.voiceGatewayIdentity)
        check(node.voiceCredential()?.field == "deviceToken", "Approved Talk credential is reused")
        node.gatewayURL = "wss://another.test"
        check(node.voiceCredential() == nil && node.deviceToken.isEmpty, "No token should follow a changed gateway")
        node.token = ""
        check(node.voiceCredential() == nil, "Node pairing does not grant voice access")
        node.token = "MASTER_TEST_ONLY"
        node.resetVoiceAccess()

        let ws = WSClient()
        let relay = OpenClawTalkRelay(agentId: "nurse", model: "gpt-live-1-codex", client: ws) { _ in params }
        var starts = 0
        var audio = 0
        var clears = 0
        var transcript = ""
        var errors: [String] = []
        relay.onReady = { contract in
            check(contract.inputRate == 24000 && contract.outputRate == 24000, "Negotiated PCM rate")
            starts += 1
        }
        relay.onAudio = { data in check(data.count == 4, "PCM payload decoded"); audio += 1 }
        relay.onClear = { clears += 1 }
        relay.onTranscript = { _, text in transcript = text }
        relay.onError = { errors.append($0) }
        relay.start { _ in }
        talkEvent(ws, "ready")
        check(starts == 0, "Ignore Talk events before authentication")
        authenticateTalk(ws)
        let creation = ws.sent.last!["params"] as! [String: Any]
        check(creation["sessionKey"] as? String == "agent:nurse:clawwatch-voice", "Route to selected agent's stable voice history")
        check(creation["model"] as? String == "gpt-live-1-codex", "Respect explicit subscription model")
        check(creation["transport"] as? String == "gateway-relay", "Use Gateway relay, not provider media")
        relay.appendAudio(Data([1, 0]))
        check(ws.sent.last?["method"] as? String == "talk.session.create", "No audio before ready")
        talkEvent(ws, "ready") // The real Gateway may emit this before the create response.
        talkEvent(ws, "transcript", extra: ["role": "user", "text": "hello"])
        talkSession(ws, model: "gpt-live-1-codex")
        check(starts == 1 && transcript == "hello", "Preserve events racing the create response")
        talkEvent(ws, "ready")
        check(starts == 1, "Do not start the microphone twice")
        let pcm = Data([1, 0, 2, 0]).base64EncodedString()
        talkEvent(ws, "audio", session: "another-call", extra: ["audioBase64": pcm, "talkEvent": ["turnId": "old"]])
        check(audio == 0, "Never play another session's audio")
        talkEvent(ws, "audio", extra: ["audioBase64": pcm, "talkEvent": ["turnId": "turn-1"]])
        talkEvent(ws, "audio", extra: ["audioBase64": pcm, "talkEvent": ["turnId": "turn-2"]])
        talkEvent(ws, "clear", extra: ["talkEvent": ["turnId": "turn-1"]])
        check(clears == 1, "A delayed clear must not cut off a newer response")
        talkEvent(ws, "clear", extra: ["talkEvent": ["turnId": "turn-2"]])
        talkEvent(ws, "audio", extra: ["audioBase64": pcm, "talkEvent": ["turnId": "turn-2"]])
        check(audio == 2 && clears == 2, "Discard audio arriving after interruption")
        relay.appendAudio(Data([1, 0, 2, 0]))
        let upload = ws.sent.last!["params"] as! [String: Any]
        check(upload["audioBase64"] as? String == pcm && upload["sessionId"] as? String == "relay-1", "Audio is a Talk RPC, not a raw binary frame")
        reply(ws, method: "talk.session.appendAudio", payload: ["ok": true])
        relay.close()
        check(!ws.closed && ws.sent.last?["method"] as? String == "talk.session.close", "Keep socket through close acknowledgement")
        reply(ws, method: "talk.session.close", payload: ["ok": true])
        check(ws.closed && errors.isEmpty, "Cleanly close the provider session")

        // Stop while creation is in flight; never abandon the late provider allocation.
        let lateWS = WSClient()
        let late = OpenClawTalkRelay(agentId: "nurse", model: nil, client: lateWS) { _ in params }
        late.onReady = { _ in fatalError("Stopped session became ready") }
        late.start { _ in }; authenticateTalk(lateWS)
        late.close()
        talkSession(lateWS)
        check(lateWS.sent.last?["method"] as? String == "talk.session.close", "Close a late-created session")
        reply(lateWS, method: "talk.session.close", payload: ["ok": true])

        for (model, rate) in [("gpt-realtime-2.1", 24000), ("gpt-live-1", 16000)] {
            let invalidWS = WSClient()
            let invalid = OpenClawTalkRelay(agentId: "nurse", model: nil, client: invalidWS) { _ in params }
            var rejected = false
            invalid.onError = { _ in rejected = true }
            invalid.onReady = { _ in fatalError("Unsupported session started capture") }
            invalid.start { _ in }; authenticateTalk(invalidWS)
            talkSession(invalidWS, model: model, inputRate: rate)
            check(rejected, "Reject unsupported models/audio before microphone capture")
            reply(invalidWS, method: "talk.session.close", payload: ["ok": true])
        }

        let slowWS = WSClient()
        let slow = OpenClawTalkRelay(agentId: "nurse", model: nil, client: slowWS) { _ in params }
        var stalled = false
        slow.onError = { _ in stalled = true }
        slow.start { _ in }; authenticateTalk(slowWS); talkSession(slowWS); talkEvent(slowWS, "ready")
        for _ in 0..<20 { slow.appendAudio(Data(count: 48000)) }
        check(stalled, "Bound unacknowledged microphone uploads")
        reply(slowWS, method: "talk.session.close", payload: ["ok": true])
        print("PASS: Talk auth, subscription/API contract, ordering, session isolation, interruption, cleanup and backpressure")
    }

    @MainActor static func testTalkVoiceLifecycle() {
        let node = OpenClawNodeService.shared
        node.gatewayURL = "wss://gateway.test"
        node.token = "MASTER_TEST_ONLY"
        node.resetVoiceAccess()
        let voice = VoiceHarness()
        voice.backend = .openClaw
        voice.start(agentId: "assistant")
        let ws = WSClient.instances.last!
        ws.onOpen?()
        check(voice.listeningWhileConnecting && voice.engine.running, "Live opens the mic before gateway authentication")
        var samples = Data()
        for index in 0..<150 {
            let chunk = Data(repeating: UInt8(index), count: 4096)
            samples.append(chunk)
            voice.captureEarly(chunk)
        }
        authenticateTalk(ws)
        talkSession(ws)
        let uploadMethod = "talk.session.appendAudio"
        check(!ws.sent.contains { $0["method"] as? String == uploadMethod }, "Do not upload until Talk is ready")
        talkEvent(ws, "ready")
        check(voice.state == .live && voice.engine.running, "Live capture continues when Talk is ready")
        talkEvent(ws, "ready")
        var received = Data()
        var cursor = 0
        while cursor < ws.sent.count {
            let request = ws.sent[cursor]
            cursor += 1
            guard request["method"] as? String == uploadMethod else { continue }
            let params = request["params"] as! [String: Any]
            received.append(Data(base64Encoded: params["audioBase64"] as! String)!)
            ws.frame(["type": "res", "id": request["id"]!, "ok": true, "payload": ["ok": true]])
        }
        check(received == samples.suffix(576_000), "Flush exactly the newest 12 seconds once and in order")
        print("PASS: Live buffers through a slow connection, trims old samples and uploads only after ready")
        talkEvent(ws, "audio", extra: ["audioBase64": "AQA=", "talkEvent": ["turnId": "turn"]])
        talkEvent(ws, "mark", extra: ["markName": "played"])
        check(!ws.sent.contains { $0["method"] as? String == "talk.session.acknowledgeMark" }, "Do not acknowledge unplayed audio")
        voice.completePlayback()
        check(ws.sent.last?["method"] as? String == "talk.session.acknowledgeMark", "Acknowledge actual playback completion")
        reply(ws, method: "talk.session.acknowledgeMark", payload: ["ok": true])
        talkEvent(ws, "error", extra: ["message": "recoverable audio warning", "phase": "stream"])
        check(voice.state == .live && voice.engine.running && voice.notice != nil, "Recoverable provider warnings keep the call alive")
        talkEvent(ws, "error", extra: ["message": "provider failed"])
        check(voice.state == .error && !voice.engine.running && voice.lastError == "provider failed", "Visible provider error releases microphone")
        reply(ws, method: "talk.session.close", payload: ["ok": true])
        voice.start()
        let next = WSClient.instances.last!
        check(next !== ws && voice.lastError == nil, "Retry opens a fresh Talk session")
        ws.onClose?("late callback")
        check(voice.state == .connecting, "Old relay callbacks cannot stop a replacement")
        voice.stop()
        check(next.closed, "Stop before authentication closes immediately")
        voice.talkModel = .local
        voice.start(agentId: "assistant")
        let local = WSClient.instances.last!
        local.onOpen?()
        authenticateTalk(local)
        let connect = local.sent.first { $0["method"] as? String == "connect" }?["params"] as? [String: Any]
        check(connect?["scopes"] as? [String] == ["operator.talk", "operator.read"], "Local Talk needs chat read access")
        let create = local.sent.last?["params"] as? [String: Any]
        check(create?["provider"] as? String == "rc-voice" && create?["model"] == nil, "Use the local voice provider's model")
        voice.stop()
        reply(local, method: "talk.session.create", error: "cancelled")
        check(local.closed, "Cancel pending local session on stop")
        print("PASS: local Talk uses rc-voice with Talk and read scopes")
        voice.beginConversation(agentID: "Studio", holding: true)
        let cancelled = WSClient.instances.last!
        _ = voice.turn.capture(Data([1, 0]), rms: 0.1, sampleRate: 24000)
        voice.releaseHold()
        check(voice.sendWhenReady && !voice.hasCaptureTap, "Early release keeps the recording until ready")
        voice.stop()
        cancelled.onOpen?()
        check(voice.state == .idle && cancelled.closed && !voice.sendWhenReady, "Stop cancels early recording")
        voice.beginConversation(agentID: "Studio", holding: true)
        let early = WSClient.instances.last!
        _ = voice.turn.capture(Data([2, 0]), rms: 0.1, sampleRate: 24000)
        voice.releaseHold()
        early.onOpen?()
        authenticateTalk(early)
        talkSession(early, model: "nemotron")
        check(voice.sendWhenReady && !voice.hasCaptureTap, "Keep microphone off until the relay is ready")
        talkEvent(early, "ready")
        let uploads = early.sent.filter { $0["method"] as? String == "talk.session.appendAudio" }
        check(uploads.count == 1 && !voice.sendWhenReady && voice.inputMode == .released, "Upload early recording once")
        let earlyParams = uploads.first?["params"] as? [String: Any]
        check(earlyParams?["audioBase64"] as? String == Data([2, 0]).base64EncodedString(), "Cancelled recording must be gone")
        reply(early, method: "talk.session.appendAudio")
        reply(early, method: "talk.session.appendAudio")
        voice.stop()
        reply(early, method: "talk.session.close")
        voice.beginConversation(agentID: "Studio", holding: true)
        let inline = WSClient.instances.last!
        inline.onOpen?()
        authenticateTalk(inline)
        let thread = inline.sent.last?["params"] as? [String: Any]
        check(thread?["sessionKey"] as? String == "agent:studio:agentondemand-chat", "Use gateway chat context")
        talkSession(inline)
        talkEvent(inline, "ready")
        check(voice.hasCaptureTap && voice.inputMode == .held, "Hold opens microphone")
        let generation = voice.captureGeneration
        let beforeCapture = inline.sent.count
        _ = voice.turn.capture(Data([1, 0]), rms: 0.1, sampleRate: 24000)
        check(inline.sent.count == beforeCapture, "No network upload before release")
        voice.releaseHold()
        check(voice.turn.sending && inline.sent.count == beforeCapture + 1, "Start buffered upload on release")
        reply(inline, method: "talk.session.appendAudio")
        check(!voice.turn.sending, "Accept another turn after uploading")
        check(!voice.hasCaptureTap && voice.captureGeneration != generation && voice.engine.running, "Release invalidates mic buffers but keeps playback")
        check(inline.sent.last?["method"] as? String == "talk.session.appendAudio", "Finish turn for provider speech detection")
        let tail = inline.sent.last?["params"] as! [String: Any]
        check(Data(base64Encoded: tail["audioBase64"] as! String) == Data(count: 48000), "Only silence after release")
        reply(inline, method: "talk.session.appendAudio")
        let flushed = inline.sent.count
        voice.beginConversation(agentID: "other", holding: true)
        check(!voice.hasCaptureTap, "A second agent cannot take over the active session")
        voice.beginConversation(agentID: "Studio", holding: true)
        check(voice.hasCaptureTap && WSClient.instances.last === inline, "Next press reuses this conversation")
        voice.releaseHold()
        check(inline.sent.count == flushed, "Empty presses must not enqueue extra silence")
        voice.beginConversation(agentID: "Studio", holding: false)
        voice.toggleMute()
        check(!voice.hasCaptureTap && voice.inputMode == .muted, "Hands-free mute detaches input")
        voice.toggleMute()
        check(voice.hasCaptureTap && voice.inputMode == .handsFree, "Unmute restores hands-free")
        talkEvent(inline, "transcript", extra: ["role": "user", "text": "hello"])
        check(voice.isThinking, "Local Live shows pending reply")
        talkEvent(inline, "transcript", extra: ["role": "assistant", "text": "hi"])
        check(!voice.isThinking, "Answer ends the wait")
        voice.stop()
        reply(inline, method: "talk.session.close", payload: ["ok": true])
        check(!voice.engine.running && voice.conversationAgentID == nil, "End releases conversation")
        print("PASS: inline Talk, scoped history, hold cancellation, release, resume, mute and cleanup")
        voice.microphoneAllowed = false
        let beforeDenied = WSClient.instances.count
        voice.start()
        check(voice.state == .error && WSClient.instances.count == beforeDenied, "Denied microphone must not allocate a provider session")
        print("PASS: native Talk microphone gating, playback acknowledgement, failure teardown and retry")
    }
}
