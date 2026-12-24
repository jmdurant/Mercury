import Foundation
import XCTest
@testable import AgentCore

final class DeviceActionTests: XCTestCase {
    func testValidateInputsAndEncodeOneParameter() throws {
        for value in ["", "file:///tmp", "intent://test", "tel:123", "shortcuts://run-shortcut?name=Test",
                      "https://user@host.example", "https://host.example/a\nb", "https://a.example\\path"] {
            XCTAssertThrowsError(try DeviceAction(kind: .link, value: value), value)
        }
        XCTAssertThrowsError(try DeviceAction(kind: .reminder, parameters: ["title": "   "]))
        XCTAssertThrowsError(try DeviceAction(kind: .link, parameters: ["url": 0]))
        XCTAssertThrowsError(try DeviceAction(kind: .shortcut, parameters: ["name": "Test", "input": "clipboard"]))
        let shortcut = try DeviceAction(kind: .shortcut, parameters: ["name": "A&B + #1"])
        XCTAssertNil(shortcut.launchURL(android: true))
        XCTAssertEqual(shortcut.launchURL(android: false)?.absoluteString,
                       "shortcuts://run-shortcut?name=A%26B%20%2B%20%231")
        let route = try DeviceAction(kind: .directions, parameters: ["destination": "A & B+?x=0"])
        XCTAssertEqual(route.launchURL(android: false)?.absoluteString,
                       "https://maps.apple.com/directions?destination=A%20%26%20B%2B%3Fx%3D0")
        XCTAssertEqual(route.launchURL(android: true)?.absoluteString,
                       "https://www.google.com/maps/dir/?api=1&destination=A%20%26%20B%2B%3Fx%3D0")
    }

    @MainActor
    func testAndroidLaunchRequiresOneExactPackageAndGateway() async throws {
        let name = "org.example.player"
        let review = DeviceActionReview(load: { _ in nil }, save: { _, _ in })
        review.androidPackage = name
        let launch = try DeviceAction(kind: .launchApp, parameters: ["package": name])
        let mode = try await review.request(launch)
        XCTAssertEqual(mode, .automatic)
        XCTAssertNil(launch.launchURL(android: true))
        XCTAssertThrowsError(try DeviceAction(kind: .launchApp, parameters: ["package": name, "url": "https://example.org"]))
        XCTAssertEqual(AgentTrustPolicy.requiredConsents(for: "app.launch"), [.actions])
        await expect(.disabled) { try await review.request(launch, telegramChat: 7) }
        review.androidPackage = name + ".other"
        XCTAssertFalse(review.canPerform(launch, under: mode))
        await expect(.disabled) { try await review.request(launch) }
    }

    func testAltitudeAndFocusQuestionsAreReadOnly() {
        XCTAssertEqual(AgentReadQuery.command(for: "Is Do Not Disturb on?"), "#focus")
        XCTAssertEqual(AgentReadQuery.command(for: "What’s my altitude?"), "#altitude")
        XCTAssertNil(AgentReadQuery.command(for: "Turn on Do Not Disturb"))
        XCTAssertNil(AgentReadQuery.command(for: "What is my elevation? #open https://example.org"))
        for alias in ["#alt", "#altitude"] {
            XCTAssertEqual(AgentTrustPolicy.requiredConsents(for: alias), [.location])
        }
    }

    func testNaturalQuestionsKeepCategoryChecks() {
        for (question, category) in [("How many steps today?", AgentConsent.health),
                                     ("Where am I?", .location), ("What’s on my calendar?", .calendar),
                                     ("What was my last workout?", .health), ("What’s the weather?", .location),
                                     ("When am I free?", .calendar), ("Am I free now?", .calendar),
                                     ("When is my next meeting?", .calendar), ("What are my reminders?", .calendar)] {
            let cmd = AgentReadQuery.command(for: question)
            XCTAssertTrue(AgentTrustPolicy.requiredConsents(for: cmd ?? "").contains(category))
        }
        XCTAssertNil(AgentReadQuery.command(for: "Open a web link"))
        XCTAssertNil(AgentReadQuery.command(for: "Where am I? #open https://example.org"))
        XCTAssertNil(AgentReadQuery.command(for: "Call Jane"))
    }

    func testTransportCategories() {
        for (command, kind) in [("#OPEN", DeviceAction.Kind.link), ("#navigate", .directions),
                                ("#directions", .directions), ("#remind", .reminder),
                                ("#call", .telegramCall), ("#play", .music)] {
            XCTAssertEqual(DeviceAction.Kind.telegramCommand(command + " test"), kind)
            let required = AgentTrustPolicy.requiredConsents(for: kind.rawValue)
            XCTAssertTrue(required.contains(.actions))
            XCTAssertEqual(required, AgentTrustPolicy.requiredConsents(for: command))
        }
        XCTAssertNil(DeviceAction.Kind.telegramCommand("#reminders"))
        XCTAssertNil(DeviceAction.Kind.telegramCommand("#shortcut Test"))
        XCTAssertEqual(AgentTrustPolicy.requiredConsents(for: "shortcuts.run"), [.actions])
        XCTAssertEqual(AgentTrustPolicy.requiredConsents(for: "reminders.add"), [.actions, .calendar])
        XCTAssertEqual(AgentTrustPolicy.requiredConsents(for: "maps.navigate"), [.actions, .location])
    }

    @MainActor
    private func expect(_ failure: ActionFailure, _ work: () async throws -> Void) async {
        do {
            try await work()
            XCTFail("Expected \(failure.code)")
        } catch {
            XCTAssertEqual(error as? ActionFailure, failure)
        }
    }

    @MainActor
    private func start(_ review: DeviceActionReview, action: DeviceAction, telegram: Int64? = nil)
        async throws -> (Task<Void, Error>, UUID) {
        let task = Task { _ = try await review.request(action, telegramChat: telegram, timeoutMs: 2000) }
        for _ in 0..<100 where review.pending == nil { await Task.yield() }
        return (task, try XCTUnwrap(review.pending?.id))
    }

    @MainActor
    func testAutomaticDefaultsForBothSourcesWithoutForeground() async throws {
        let review = DeviceActionReview(load: { _ in nil }, save: { _, _ in })
        XCTAssertFalse(review.foreground)
        for kind in DeviceAction.Kind.allCases {
            XCTAssertEqual(review.mode(for: kind), .automatic)
            let action = try DeviceAction(kind: kind, value: kind == .link ? "https://example.org" : "Test")
            if kind == .shortcut {
                await expect(.disabled) { try await review.request(action) }
                review.shortcutName = action.value
            }
            if kind == .launchApp {
                await expect(.disabled) { try await review.request(action) }
                review.androidPackage = "Other"
                await expect(.disabled) { try await review.request(action) }
                review.androidPackage = action.value
                XCTAssertEqual(AgentTrustPolicy.requiredConsents(for: kind.rawValue), [.actions])
            }
            if DeviceAction.Kind.iPhone.contains(kind) || DeviceAction.Kind.android.contains(kind) {
                let mode = try await review.request(action)
                XCTAssertEqual(mode, .automatic)
                XCTAssertTrue(review.canPerform(action, under: mode))
            } else {
                await expect(.disabled) { try await review.request(action) }
            }
            if kind != .shortcut && kind != .launchApp {
                let mode = try await review.request(action, telegramChat: 123)
                XCTAssertEqual(mode, .automatic)
            } else {
                await expect(.disabled) { try await review.request(action, telegramChat: 123) }
            }
            XCTAssertNil(review.pending)
        }
    }

    @MainActor
    func testModeChangesArePerActionAndCannotApprovePendingRequests() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let review = DeviceActionReview(defaults: defaults)
        let link = try DeviceAction(kind: .link, value: "https://example.org")
        let directions = try DeviceAction(kind: .directions, value: "North Station")
        review.setMode(.ask, for: .link)
        XCTAssertEqual(review.mode(for: .directions), .automatic)
        review.foreground = true
        let (telegram, id) = try await start(review, action: link, telegram: 123)
        try await review.request(directions)
        XCTAssertEqual(review.pending?.id, id)
        review.setMode(.automatic, for: .link)
        await expect(.cancelled) { try await telegram.value }
        XCTAssertNil(review.pending)
        try await review.request(link, telegramChat: 123)
        review.setMode(.disabled, for: .link)
        XCTAssertFalse(review.canPerform(link, under: .automatic))
        let restored = DeviceActionReview(defaults: defaults)
        await expect(.disabled) { try await restored.request(link) }
        await expect(.disabled) { try await restored.request(link, telegramChat: 123) }
        restored.setMode(.automatic, for: .link)
        try await DeviceActionReview(defaults: defaults).request(link)
    }

    @MainActor
    func testSavedChoicesSurviveModeUpgrade() {
        let preferences = ["gatewayActions": "url.open", "actionMode.#call": "unknown"]
        let review = DeviceActionReview(load: { preferences[$0] }, save: { _, _ in })
        XCTAssertEqual(review.mode(for: .link), .ask)
        XCTAssertEqual(review.mode(for: .directions), .disabled)
        XCTAssertEqual(review.mode(for: .telegramCall), .disabled)
        XCTAssertEqual(review.mode(for: .music), .automatic)
    }

    @MainActor
    func testAskEveryTimeAndNamedShortcut() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let review = DeviceActionReview(defaults: defaults)
        let action = try DeviceAction(kind: .shortcut, value: "Lights")
        await expect(.disabled) { try await review.request(action) }
        review.setMode(.ask, for: .shortcut)
        review.shortcutName = "Other"
        await expect(.disabled) { try await review.request(action) }
        review.shortcutName = "Lights"
        let restored = DeviceActionReview(defaults: defaults)
        await expect(.inactive) { try await restored.request(action) }
        restored.foreground = true
        await expect(.disabled) { try await restored.request(action, telegramChat: 1) }
        let (first, id) = try await start(restored, action: action)
        await expect(.busy) { try await restored.request(action) }
        restored.answer(id, allow: true)
        try await first.value
        XCTAssertNil(restored.pending)
        let (second, next) = try await start(restored, action: action)
        restored.answer(id, allow: true)
        XCTAssertEqual(restored.pending?.id, next)
        restored.setMode(.disabled, for: .shortcut)
        await expect(.disabled) { try await second.value }
        XCTAssertNil(restored.pending)
    }

    @MainActor
    func testTimeoutCancellationAndTelegramReview() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let review = DeviceActionReview(defaults: defaults)
        let link = try DeviceAction(kind: .link, value: "https://example.org")
        review.setMode(.ask, for: .link)
        review.foreground = true
        let (telegram, id) = try await start(review, action: link, telegram: 123)
        review.cancelGatewayRequest()
        XCTAssertEqual(review.pending?.id, id)
        review.answer(id, allow: false)
        await expect(.cancelled) { try await telegram.value }
        await expect(.expired) { try await review.request(link, timeoutMs: 15) }
        XCTAssertNil(review.pending)
        let (cancelled, _) = try await start(review, action: link)
        cancelled.cancel()
        await expect(.cancelled) { try await cancelled.value }
        let (inactive, _) = try await start(review, action: link)
        review.foreground = false
        await expect(.inactive) { try await inactive.value }
        XCTAssertNil(review.pending)
    }
}
