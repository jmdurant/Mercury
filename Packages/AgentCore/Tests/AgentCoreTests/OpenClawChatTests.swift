import XCTest
@testable import AgentCore

final class OpenClawChatTests: XCTestCase {
    private let chat = OpenClawChat()
    private let socket = MockWebSocketTransport()

    private func start(_ socket: MockWebSocketTransport, writable: Bool = true, gateway: String = "first") {
        chat.start(agentID: "Nurse-Claw", client: socket, writable: writable, gateway: gateway,
                   parameters: { ["nonce": $0, "role": "operator"] }, connect: { _ in })
        XCTAssertFalse(chat.send("too early"))
        socket.authenticate()
        XCTAssertEqual(socket.sent.last?["method"] as? String, "chat.history")
        XCTAssertEqual(chat.sessionKey, "agent:nurse-claw:agentondemand-chat")
        socket.reply(method: "chat.history", payload: [
            "sessionId": "thread-1",
            "messages": [
                ["role": "user", "content": "hi"],
                ["role": "toolResult", "content": "internal"],
                ["role": "assistant", "content": [
                    ["type": "thinking", "text": "internal"],
                    ["type": "text", "text": "hello"]
                ]]
            ]
        ])
    }

    private func event(_ state: String, _ text: String, _ run: String = "run-1", key: String? = nil) {
        socket.deliver(["type": "event", "event": "chat", "payload": [
            "sessionKey": key ?? chat.sessionKey, "runId": run, "state": state,
            "message": ["role": "assistant", "content": [["type": "text", "text": text]]]
        ]])
    }

    func testVoiceHistoryRefreshIsScopedAndDoesNotInterruptSending() {
        start(socket)
        let count = socket.sent.count
        chat.refreshAfterVoice(agentID: "someone-else")
        XCTAssertEqual(socket.sent.count, count)
        chat.refreshAfterVoice(agentID: "Nurse-Claw")
        XCTAssertEqual(socket.sent.count, count + 1)
        XCTAssertEqual(socket.sent.last?["method"] as? String, "chat.history")
        socket.reply(method: "chat.history", payload: ["messages": [["role": "assistant", "content": "spoken reply"]]])
        XCTAssertEqual(chat.messages.last?.text, "spoken reply")
        XCTAssertTrue(chat.send("follow up"))
        chat.refreshAfterVoice(agentID: "Nurse-Claw")
        XCTAssertTrue(chat.waiting)
        XCTAssertEqual(socket.sent.last?["method"] as? String, "chat.send")
        chat.close()
    }

    func testHistorySendStreamAndIsolation() throws {
        start(socket)
        XCTAssertEqual(chat.messages.map(\.text), ["hi", "hello"])
        XCTAssertTrue(chat.send("question"))
        XCTAssertFalse(chat.send("duplicate"))
        let params = try XCTUnwrap(socket.sent.last?["params"] as? [String: Any])
        XCTAssertEqual(params["message"] as? String, "question")
        XCTAssertEqual(params["sessionId"] as? String, "thread-1")
        XCTAssertEqual(params["sessionKey"] as? String, chat.sessionKey)
        XCTAssertEqual(params["deliver"] as? Bool, false)
        XCTAssertNotNil(params["idempotencyKey"] as? String)
        socket.reply(method: "chat.send", payload: ["runId": "run-1"])
        event("delta", "wrong chat", key: "agent:other:agentondemand-chat")
        event("final", "wrong run", "run-2")
        XCTAssertTrue(chat.waiting)
        XCTAssertEqual(chat.reply, "")
        event("delta", "part")
        event("delta", "partial")
        XCTAssertEqual(chat.reply, "partial")
        event("final", "finished")
        event("final", "duplicate")
        XCTAssertFalse(chat.waiting)
        XCTAssertEqual(chat.messages.map(\.text), ["hi", "hello", "question", "finished"])
        chat.close()
        XCTAssertTrue(socket.closed)
        XCTAssertTrue(chat.messages.isEmpty)
    }

    func testFailedSendAndStaleFrames() {
        start(socket)
        XCTAssertTrue(chat.send("draft"))
        socket.reply(method: "chat.send", error: "denied")
        XCTAssertEqual(chat.failedDraft, "draft")
        XCTAssertEqual(chat.error, "denied")
        let new = MockWebSocketTransport()
        start(new)
        socket.onClose?("late close")
        event("final", "late reply")
        XCTAssertTrue(chat.ready)
        XCTAssertEqual(chat.messages.count, 2)
        XCTAssertFalse(new.sent.contains { $0["method"] as? String == "chat.send" })
    }

    func testSuspendedPendingSendIsScopedAndNeverReplayed() {
        start(socket)
        XCTAssertTrue(chat.send("check first"))
        chat.suspend()
        XCTAssertTrue(socket.closed)
        XCTAssertTrue(chat.messages.isEmpty)
        XCTAssertEqual(chat.failedDraft, "check first")
        let next = MockWebSocketTransport()
        start(next)
        XCTAssertEqual(chat.failedDraft, "check first")
        XCTAssertFalse(next.sent.contains { $0["method"] as? String == "chat.send" })
        chat.discardFailedDraft()
        XCTAssertNil(chat.failedDraft)
        XCTAssertTrue(chat.send("another"))
        chat.suspend()
        start(MockWebSocketTransport(), gateway: "second")
        XCTAssertNil(chat.failedDraft)
        XCTAssertTrue(chat.send("private"))
        chat.suspend()
        chat.start(agentID: "other", client: MockWebSocketTransport(), writable: true, gateway: "second",
                   parameters: { _ in [:] }, connect: { _ in })
        XCTAssertNil(chat.failedDraft)
        chat.close()
    }

    func testAcknowledgedAndStreamingTurnsAreNotRestored() {
        start(socket)
        XCTAssertTrue(chat.send("accepted"))
        socket.reply(method: "chat.send", payload: ["runId": "one"])
        chat.suspend()
        XCTAssertNil(chat.failedDraft)
        let next = MockWebSocketTransport()
        start(next)
        XCTAssertTrue(chat.send("streaming"))
        let id = next.sent.last?["id"] as? String ?? ""
        next.deliver(["type": "event", "event": "chat", "payload": [
            "sessionKey": chat.sessionKey, "runId": id, "state": "delta",
            "message": ["role": "assistant", "content": "In progress"]
        ]])
        XCTAssertEqual(chat.reply, "In progress")
        chat.fail("offline")
        XCTAssertNil(chat.failedDraft)
        chat.close()
    }

    func testExplicitCloseDiscardsRecovery() {
        start(socket)
        XCTAssertTrue(chat.send("unsent"))
        chat.fail("disconnected")
        chat.close()
        start(MockWebSocketTransport())
        XCTAssertNil(chat.failedDraft)
    }

    func testReadOnlyAndPendingApproval() {
        start(socket, writable: false)
        XCTAssertFalse(chat.send("blocked"))
        XCTAssertEqual(chat.messages.count, 2)
        XCTAssertNotNil(chat.error)
        let result = OpenClawPairing.rejection(["code": "NOT_PAIRED",
            "details": ["code": "PAIRING_REQUIRED", "requestId": "full-request-id"]])
        XCTAssertTrue(result.pending)
        XCTAssertTrue(result.message.contains("openclaw devices approve full-request-id"))
        XCTAssertFalse(OpenClawPairing.rejection(["code": "PAIRING_REJECTED"]).pending)
        XCTAssertTrue(OpenClawPairing.rejection(["code": "INVALID_REQUEST",
            "details": ["code": "AUTH_BOOTSTRAP_TOKEN_INVALID"]]).expired)
    }

    func testScopedHandoffAndGatewayValidation() throws {
        let payload: [String: Any] = ["role": "node", "deviceToken": "node-token", "deviceTokens": [
            ["role": "operator", "deviceToken": "operator-token", "scopes": ["operator.read", "operator.talk"]]
        ]]
        let url = URL(string: "wss://gateway.test")
        let grant = try XCTUnwrap(OpenClawOperatorGrant.handoff(auth: payload, gateway: "first", bootstrap: true, url: url))
        XCTAssertTrue(grant.allows("operator.read"))
        XCTAssertTrue(grant.allows("operator.talk"))
        XCTAssertFalse(grant.allows("operator.write"))
        XCTAssertNil(OpenClawOperatorGrant.load(try JSONEncoder().encode(grant), gateway: "second"))
        XCTAssertNil(OpenClawOperatorGrant.handoff(auth: payload, gateway: "first", bootstrap: false, url: url))
        XCTAssertNil(OpenClawOperatorGrant.handoff(auth: payload, gateway: "first", bootstrap: true,
                                                  url: URL(string: "ws://public.test")))
        for address in ["ws://public.test", "ws://10.999.0.1", "wss://user@host", "ws-test", "wss://gateway/#foo"] {
            let data = try JSONSerialization.data(withJSONObject: ["url": address, "bootstrapToken": "example"])
            XCTAssertNil(OpenClawSetupCode.decode(OpenClawSigning.base64url(data)))
        }
        XCTAssertNil(OpenClawSetupCode.decode(OpenClawSigning.base64url(Data(#"{"url":"wss://gateway.test"}"#.utf8))))
    }
}
