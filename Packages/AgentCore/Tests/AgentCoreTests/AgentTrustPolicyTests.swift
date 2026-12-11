import XCTest
@testable import AgentCore

final class AgentTrustPolicyTests: XCTestCase {

    func testRequiredConsentsPreventAliasCollisions() {
        XCTAssertEqual(AgentTrustPolicy.requiredConsents(for: "#cal"), [.calendar])
        XCTAssertEqual(AgentTrustPolicy.requiredConsents(for: "#call Alice"), [.actions])
        XCTAssertEqual(AgentTrustPolicy.requiredConsents(for: "#CALL Alice"), [.actions])
        XCTAssertEqual(AgentTrustPolicy.requiredConsents(for: "#remind buy milk"), [.calendar, .actions])
        XCTAssertEqual(AgentTrustPolicy.requiredConsents(for: "#play song"), [.media, .actions])
        XCTAssertEqual(AgentTrustPolicy.requiredConsents(for: "#navigate home"), [.location, .actions])
    }

    func testCompositeCommandsRequireAllUnderlyingCategories() {
        XCTAssertEqual(AgentTrustPolicy.requiredConsents(for: "#status"), [.health, .location, .calendar, .media])
        XCTAssertEqual(AgentTrustPolicy.requiredConsents(for: "#json"), [.health, .location])
        XCTAssertEqual(AgentTrustPolicy.requiredConsents(for: "health.snapshot"), [.health, .location])
        XCTAssertEqual(AgentTrustPolicy.requiredConsents(for: "watch.health"), [.health, .location])
    }

    func testConsentDenialReportsMissingCategories() {
        let granted: Set<AgentConsent> = [.health]
        let denial = AgentTrustPolicy.consentDenial(
            requiring: AgentTrustPolicy.requiredConsents(for: "#json"),
            isConsented: { granted.contains($0) }
        )
        XCTAssertEqual(denial, "Location access is disabled")

        let allowed = AgentTrustPolicy.consentDenial(
            requiring: AgentTrustPolicy.requiredConsents(for: "watch.heart"),
            isConsented: { granted.contains($0) }
        )
        XCTAssertNil(allowed)
    }

    func testAllowedOpenURLOnlyPermitsHttpAndHttpsWithHost() {
        XCTAssertEqual(
            AgentTrustPolicy.allowedOpenURL("https://example.com/a?b=1")?.absoluteString,
            "https://example.com/a?b=1"
        )
        XCTAssertEqual(
            AgentTrustPolicy.allowedOpenURL("  HTTP://example.com  ")?.scheme?.lowercased(),
            "http"
        )
        for unsafe in ["tel:5551234", "facetime://alice", "sms:5551234", "file:///etc/passwd", "javascript:alert(1)", "https://", ""] {
            XCTAssertNil(AgentTrustPolicy.allowedOpenURL(unsafe), "Expected rejection for \(unsafe)")
        }
    }
}
