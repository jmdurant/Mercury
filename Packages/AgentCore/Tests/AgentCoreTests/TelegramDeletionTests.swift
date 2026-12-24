import XCTest
@testable import AgentCore

final class TelegramDeletionTests: XCTestCase {
    @MainActor func testSecondTapWhileCheckingRightsCannotSend() async {
        let flow = TelegramDeletion(chat: 1, message: 2)
        let both = TelegramDeletionRights(onlyMe: true, everyone: true)
        await flow.load { _, _ in both }
        var sends = 0
        let accepted = await flow.confirm(revoke: false, fetch: { _, _ in
            let overlap = await flow.confirm(revoke: true, fetch: { _, _ in both }) { _, _, _ in
                XCTFail("A second tap must not widen the delete scope")
            }
            XCTAssertFalse(overlap)
            return both
        }) { _, _, revoke in
            XCTAssertFalse(revoke)
            sends += 1
        }
        XCTAssertTrue(accepted)
        XCTAssertEqual(sends, 1)
    }

    @MainActor func testNoFallbackWhenPermissionsChange() async {
        let flow = TelegramDeletion(chat: -12, message: 45)
        let local = TelegramDeletionRights(onlyMe: true, everyone: false)
        await flow.load { _, _ in .init(onlyMe: false, everyone: true) }
        for revoke in [false, true] {
            let accepted = await flow.confirm(revoke: revoke, fetch: { _, _ in local }) { _, _, _ in XCTFail() }
            XCTAssertFalse(accepted)
        }
        XCTAssertEqual(flow.rights, local)
        XCTAssertNotNil(flow.error)
    }

    @MainActor func testFailedSendNeedsReloadAndExplicitConfirmation() async {
        for revoke in [false, true] {
            let flow = TelegramDeletion(chat: -12, message: 45)
            let rights = TelegramDeletionRights(onlyMe: !revoke, everyone: revoke)
            await flow.load { _, _ in rights }
            let failed = await flow.confirm(revoke: revoke, fetch: { _, _ in rights }) { _, _, _ in throw CancellationError() }
            XCTAssertFalse(failed)
            XCTAssertNil(flow.rights)
            XCTAssertNotNil(flow.error)
            await flow.load { _, _ in rights }
            let ok = await flow.confirm(revoke: revoke, fetch: { _, _ in rights }) { chat, message, scope in
                XCTAssertEqual(chat, -12)
                XCTAssertEqual(message, 45)
                XCTAssertEqual(scope, revoke)
            }
            XCTAssertTrue(ok)
            let duplicate = await flow.confirm(revoke: revoke, fetch: { _, _ in rights }) { _, _, _ in XCTFail() }
            XCTAssertFalse(duplicate)
        }
    }
}
