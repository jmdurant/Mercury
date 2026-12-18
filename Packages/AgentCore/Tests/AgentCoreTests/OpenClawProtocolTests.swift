import XCTest
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
@testable import AgentCore

final class OpenClawProtocolTests: XCTestCase {

    func testDecodeSetupCodeValidBase64URL() {
        let json = #"{"url":"wss://gateway.example.com:18789","bootstrapToken":"boot-123"}"#
        let encoded = OpenClawSigning.base64url(Data(json.utf8))
        let decoded = OpenClawSetupCode.decode("  \(encoded)\n")
        XCTAssertEqual(decoded?.url, "wss://gateway.example.com:18789")
        XCTAssertEqual(decoded?.bootstrapToken, "boot-123")
    }

    func testDecodeSetupCodeRejectsNonWebSocketOrGarbage() {
        let httpJSON = #"{"url":"https://example.com","bootstrapToken":"x"}"#
        XCTAssertNil(OpenClawSetupCode.decode(OpenClawSigning.base64url(Data(httpJSON.utf8))))
        XCTAssertNil(OpenClawSetupCode.decode("not-base64!!!"))
    }

    func testIsPrivateLANHost() {
        XCTAssertTrue(OpenClawNetworkPolicy.isPrivateLANHost("mac-studio.local"))
        XCTAssertTrue(OpenClawNetworkPolicy.isPrivateLANHost("10.0.0.5"))
        XCTAssertTrue(OpenClawNetworkPolicy.isPrivateLANHost("192.168.1.42"))
        XCTAssertTrue(OpenClawNetworkPolicy.isPrivateLANHost("172.16.0.1"))
        XCTAssertTrue(OpenClawNetworkPolicy.isPrivateLANHost("172.31.255.254"))

        XCTAssertFalse(OpenClawNetworkPolicy.isPrivateLANHost("172.15.0.1"))
        XCTAssertFalse(OpenClawNetworkPolicy.isPrivateLANHost("172.32.0.1"))
        XCTAssertFalse(OpenClawNetworkPolicy.isPrivateLANHost("gateway.example.com"))
        XCTAssertFalse(OpenClawNetworkPolicy.isPrivateLANHost("8.8.8.8"))
    }

    func testValidWebSocketURL() {
        XCTAssertNotNil(OpenClawNetworkPolicy.validWebSocketURL("ws://192.168.1.50:18789"))
        XCTAssertNotNil(OpenClawNetworkPolicy.validWebSocketURL("wss://gateway.example.com/ws"))
        XCTAssertNil(OpenClawNetworkPolicy.validWebSocketURL("https://gateway.example.com"))
        XCTAssertNil(OpenClawNetworkPolicy.validWebSocketURL("ws://localhost:0"))
        XCTAssertNil(OpenClawNetworkPolicy.validWebSocketURL("ws://localhost:65536"))
        XCTAssertNil(OpenClawNetworkPolicy.validWebSocketURL(""))
    }

    func testVoiceURLDerivationAndAgentSlugging() {
        XCTAssertEqual(
            OpenClawVoiceRouting.voiceURL(fromGateway: "ws://192.168.1.10:18789/path?x=1"),
            "ws://192.168.1.10:8795"
        )
        XCTAssertNil(OpenClawVoiceRouting.voiceURL(fromGateway: "https://example.com"))

        XCTAssertEqual(OpenClawVoiceRouting.defaultAgentId(fromTitle: "Nurse Claw 🩺"), "nurse-claw")
        XCTAssertEqual(OpenClawVoiceRouting.defaultAgentId(fromTitle: "  My_Agent -- 2 "), "my-agent-2")
        XCTAssertEqual(OpenClawVoiceRouting.normalizeName("🩺 Nurse Claw!"), "nurseclaw")
    }

    func testInvocationResultEnvelope() {
        let ok = OpenClawInvocation.resultEnvelope(id: "1", nodeId: "n1", result: ["bpm": 72])
        XCTAssertEqual(ok["ok"] as? Bool, true)
        XCTAssertNotNil(ok["payloadJSON"] as? String)
        XCTAssertNil(ok["error"])

        let denied = OpenClawInvocation.resultEnvelope(
            id: "2", nodeId: "n1", result: ["error": "Health access is disabled", "code": "PERMISSION_DENIED"]
        )
        XCTAssertEqual(denied["ok"] as? Bool, false)
        XCTAssertNil(denied["payloadJSON"])
        let err = denied["error"] as? [String: String]
        XCTAssertEqual(err?["code"], "PERMISSION_DENIED")
        XCTAssertEqual(err?["message"], "Health access is disabled")
    }

    func testV3SigningMatchesEd25519Verification() throws {
        let key = Curve25519.Signing.PrivateKey()
        let deviceId = OpenClawSigning.deviceId(for: key.publicKey)
        XCTAssertEqual(deviceId.count, 64)

        let payload = OpenClawSigning.v3Payload(
            deviceId: deviceId,
            clientId: "openclaw-ios",
            mode: "ui",
            role: "operator",
            scopes: ["operator.talk"],
            signedAtMs: 1_700_000_000_000,
            credential: "TEST_TOKEN",
            nonce: "nonce-42",
            platform: "ios",
            deviceFamily: "phone"
        )
        let sig = try key.signature(for: Data(payload.utf8))
        XCTAssertTrue(key.publicKey.isValidSignature(sig, for: Data(payload.utf8)))
        XCTAssertFalse(OpenClawSigning.base64url(sig).contains("+"))
        XCTAssertFalse(OpenClawSigning.base64url(sig).contains("/"))
        XCTAssertFalse(OpenClawSigning.base64url(sig).contains("="))
    }

    func testV3PayloadSignsNormalizedPlatformAndFamily() {
        let payload = OpenClawSigning.v3Payload(
            deviceId: "dev", clientId: "openclaw-ios", mode: "node", role: "node",
            scopes: [], signedAtMs: 1, credential: "T", nonce: "n",
            platform: " iOS ", deviceFamily: "iPhone")
        XCTAssertEqual(payload, "v3|dev|openclaw-ios|node|node||1|T|n|ios|iphone")
        XCTAssertEqual(OpenClawSigning.normalizedMetadata("Ünï iPad"), "Ünï ipad")
    }

    func testWatchBootstrapTokenFromCombinedSetupCode() throws {
        func code(_ obj: [String: String]) throws -> String {
            OpenClawSigning.base64url(try JSONSerialization.data(withJSONObject: obj))
        }
        let combined = try code(["url": "wss://gateway.test", "bootstrapToken": "phone", "watchBootstrapToken": "watch"])
        XCTAssertEqual(OpenClawSetupCode.decode(combined)?.bootstrapToken, "phone")
        XCTAssertEqual(OpenClawSetupCode.watchBootstrapToken(combined), "watch")
        XCTAssertNil(OpenClawSetupCode.watchBootstrapToken(try code(["url": "wss://gateway.test", "bootstrapToken": "phone"])))
        XCTAssertNil(OpenClawSetupCode.watchBootstrapToken(try code(["url": "http://bad", "bootstrapToken": "p", "watchBootstrapToken": "w"])))
    }
}
