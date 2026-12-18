import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import AgentCore

final class OpenClawWatchHTTPTests: XCTestCase {
    private func data(_ object: Any) -> Data { try! JSONSerialization.data(withJSONObject: object) }

    func testBaseURLFollowsTheGatewayScheme() {
        XCTAssertEqual(OpenClawWatchHTTP.baseURL(gateway: URL(string: "wss://gw.example.com")!)?.absoluteString,
                       "https://gw.example.com/api/nodes/watch")
        XCTAssertEqual(OpenClawWatchHTTP.baseURL(gateway: URL(string: "ws://10.0.0.5:18789/x?y=1")!)?.absoluteString,
                       "http://10.0.0.5:18789/api/nodes/watch")
        XCTAssertNil(OpenClawWatchHTTP.baseURL(gateway: URL(string: "ftp://gw.example.com")!))
    }

    func testRequestsUseTheGatewayMethodsAndBearer() {
        let base = URL(string: "https://gw.example.com/api/nodes/watch")!
        let challenge = OpenClawWatchHTTP.request(base, "challenge")!
        XCTAssertEqual(challenge.httpMethod, "GET")
        XCTAssertNil(challenge.httpBody)
        let poll = OpenClawWatchHTTP.request(base, "poll", bearer: "s1", timeout: 40)!
        XCTAssertEqual(poll.httpMethod, "POST")
        XCTAssertEqual(poll.url?.absoluteString, "https://gw.example.com/api/nodes/watch/poll")
        XCTAssertEqual(poll.value(forHTTPHeaderField: "Authorization"), "Bearer s1")
        XCTAssertEqual(poll.timeoutInterval, 40)
    }

    func testConnectParamsUseTheCanonicalWatchIdentity() {
        var signed = ""
        let params = OpenClawWatchHTTP.connectParams(
            deviceId: "dev", publicKey: "pk", displayName: "Watch", signedAtMs: 1, nonce: "n",
            authField: "bootstrapToken", credential: "T") { signed = $0; return "sig" }!
        XCTAssertEqual(signed, "v3|dev|openclaw-watchos|node|node||1|T|n|watchos|apple watch")
        let client = params["client"] as! [String: Any]
        XCTAssertEqual(client["id"] as? String, "openclaw-watchos")
        XCTAssertEqual(client["platform"] as? String, "watchOS")
        XCTAssertEqual(client["deviceFamily"] as? String, "Apple Watch")
        XCTAssertEqual(client["mode"] as? String, "node")
        XCTAssertEqual(params["commands"] as? [String], ["device.info", "device.status", "system.notify"])
        XCTAssertEqual(params["caps"] as? [String], [])
        XCTAssertEqual(params["auth"] as? [String: String], ["bootstrapToken": "T"])
        XCTAssertEqual((params["device"] as? [String: Any])?["signature"] as? String, "sig")
        XCTAssertNil(OpenClawWatchHTTP.connectParams(
            deviceId: "dev", publicKey: "pk", displayName: "Watch", signedAtMs: 1, nonce: "n",
            authField: "token", credential: "T") { _ in "sig" })
    }

    func testSessionCarriesTheOperatorHandoffForTalk() throws {
        let body = data(["ok": true, "sessionToken": "s", "deviceToken": "node", "nodeId": "dev", "protocol": 4,
                         "deviceTokens": [["deviceToken": "op", "role": "operator",
                                           "scopes": ["operator.read", "operator.talk"]]]])
        let session = try OpenClawWatchHTTP.session(status: 200, data: body).get()
        XCTAssertEqual(session.sessionToken, "s")
        XCTAssertEqual(session.nodeToken, "node")
        let grant = OpenClawOperatorGrant.handoff(auth: session.auth, gateway: "g", bootstrap: true,
                                                  url: URL(string: "wss://gw.example.com"))
        XCTAssertEqual(grant?.token, "op")
        XCTAssertEqual(grant?.allows("operator.talk"), true)
        XCTAssertEqual(grant?.allows("operator.write"), false)
    }

    func testFailuresAreClassified() {
        XCTAssertEqual(OpenClawWatchHTTP.Failure.from(status: 401, data: Data()), .unauthorized)
        XCTAssertEqual(OpenClawWatchHTTP.Failure.from(status: 429, data: Data(), retryAfter: "7"), .rateLimited(retryAfter: 7))
        XCTAssertEqual(OpenClawWatchHTTP.Failure.from(
            status: 400, data: data(["error": ["message": "unsupported watch node identity"]])),
            .rejected("unsupported watch node identity"))
        guard case .failure(.unauthorized) = OpenClawWatchHTTP.session(status: 401, data: Data()) else {
            return XCTFail("expected unauthorized")
        }
        guard case .success("abc") = OpenClawWatchHTTP.challengeNonce(status: 200, data: data(["ok": true, "nonce": "abc"])) else {
            return XCTFail("expected nonce")
        }
    }

    func testPollOutcomes() {
        guard case .idle = OpenClawWatchHTTP.poll(status: 200, data: data(["ok": true, "event": NSNull()])) else { return XCTFail() }
        guard case .idle = OpenClawWatchHTTP.poll(status: 409, data: Data()) else { return XCTFail() }
        guard case .ended = OpenClawWatchHTTP.poll(status: 401, data: Data()) else { return XCTFail() }
        let invoke = data(["ok": true, "event": ["event": "node.invoke.request",
                                                 "payload": ["id": "1", "nodeId": "dev", "command": "device.info"]]])
        guard case .event(let name, let payload) = OpenClawWatchHTTP.poll(status: 200, data: invoke) else { return XCTFail() }
        XCTAssertEqual(name, "node.invoke.request")
        XCTAssertEqual(payload["command"] as? String, "device.info")
    }
}
