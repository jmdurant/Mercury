import Foundation
import XCTest
@testable import AgentCore

final class ChatPrivacyTests: XCTestCase {
    func testOnlySecretChatsOfferShortTimers() {
        XCTAssertEqual(ChatPrivacy.timers(secret: false), [0, 86400, 604800, 2678400])
        XCTAssertEqual(ChatPrivacy.timers(secret: true), [0, 5, 10, 30, 60, 3600, 86400, 604800, 2678400])
        XCTAssertEqual(ChatPrivacy.duration(0), "Off")
        XCTAssertEqual(ChatPrivacy.duration(13), "13 seconds")
        XCTAssertEqual(ChatPrivacy.duration(7200), "2 hours")
        XCTAssertEqual(ChatPrivacy.duration(259200), "3 days")
    }

    func testPushProtectionKeepsOrdinaryNotificationsSeparate() {
        XCTAssertTrue(TelegramPushPrivacy.isSecret(["custom": ["encryption_id": 1]]))
        XCTAssertTrue(TelegramPushPrivacy.isSecret(["aps": ["alert": ["loc-key": "ENCRYPTED_MESSAGE"]]]))
        XCTAssertTrue(TelegramPushPrivacy.isSecret(["data": ["custom": ["secret_chat_id": "23"]]]))
        XCTAssertFalse(TelegramPushPrivacy.isSecret(["aps": ["alert": ["body": "ENCRYPTED_MESSAGE"]]]))
        XCTAssertFalse(TelegramPushPrivacy.isSecret(["custom": ["chat_id": 12]]))
    }

    func testControlUILinkDoesNotCarryGatewayCredentialsOrPaths() {
        let url = URL(string: "wss://gateway.example:8443/team/path?token=sample")
        XCTAssertEqual(ChatPrivacy.dashboard(url)?.absoluteString, "https://gateway.example:8443/")
        for value in ["ws://127.0.0.1:18789", "wss://user@gateway.example", "file:///tmp", "wss://foo.example/#token"] {
            XCTAssertNil(ChatPrivacy.dashboard(URL(string: value)))
        }
        XCTAssertNil(ChatPrivacy.dashboard(nil))
    }
}
