import Foundation

@MainActor
final class SendMessageService {
    var reject = true
    var attempts: [(String, Int64?)] = []
    func sendTextMessage(_ text: String, replyingTo id: Int64? = nil) async throws {
        attempts.append((text, id))
        await Task.yield()
        if reject { throw URLError(.cannotConnectToHost) }
    }
}

@MainActor
enum HapticService {
    static var sent = 0
    static var failed = 0
    static func reactionReceived() {}
    static func messageSent() { sent += 1 }
    static func actionFailed() { failed += 1 }
}

@MainActor
final class PhoneStore {
    var sendService: SendMessageService? = SendMessageService()
    var messages: [Message] = []
    var privacyError: String?
}

struct Message: Identifiable {
    enum StateStyle { case sending, failed, delivered, seen }
    var id: Int64
    var canReply = true
    var chatId: Int64 = 22
    var stateStyle: StateStyle = .sending
    var reactions: [String] = []
}

typealias MessageModel = Message

func withAnimation(_ action: () -> Void) { action() }
struct UpdateChatReadOutbox { let chatId: Int64, lastReadOutboxMessageId: Int64 }
struct UpdateChatBlockList { let chatId: Int64, blockList: String? }
struct UpdateMessageInteractionInfo {
    struct Info {
        struct Values { let reactions: [String] }
        var reactions: Values?
    }
    let chatId: Int64, messageId: Int64
    let interactionInfo: Info?
}

@MainActor
enum PlatformTelegram {
    static var targets: [Int64] = []
    static var accept = false
    static func sendText(chatId: Int64, text: String, replyId: Int64, completed: (Bool) -> Void) {
        precondition(chatId == 22)
        targets.append(replyId)
        completed(accept)
    }
}

@main
enum TelegramSendCases {
    @MainActor static func main() async {
        let phone = PhoneComposer()
        let service = phone.store.sendService!
        phone.draft = "typed"
        phone.sendTelegramText(phone.draft, fromDraft: true)
        phone.sendTelegramText(phone.draft, fromDraft: true)
        precondition(phone.sendingText && phone.draft == "typed")
        while phone.sendingText { await Task.yield() }
        precondition(service.attempts.count == 1 && phone.draft == "typed" && phone.store.privacyError != nil)
        service.reject = false
        phone.sendTelegramText(phone.draft, fromDraft: true)
        phone.draft = "new"
        while phone.sendingText { await Task.yield() }
        precondition(phone.draft == "new")
        phone.sendTelegramText("new", fromDraft: false)
        while phone.sendingText { await Task.yield() }
        precondition(phone.draft == "new")
        phone.sendTelegramText("new", fromDraft: true)
        while phone.sendingText { await Task.yield() }
        precondition(phone.draft.isEmpty)

        phone.draft = "keep"
        phone.replyID = 95
        let count = service.attempts.count
        phone.sendTelegramText("keep", fromDraft: true)
        precondition(!phone.sendingText && service.attempts.count == count && phone.replyID == 95)
        phone.store.messages = [Message(id: 95)]
        service.reject = true
        phone.sendTelegramText("keep", fromDraft: true)
        while phone.sendingText { await Task.yield() }
        precondition(phone.replyID == 95 && phone.draft == "keep" && service.attempts.last?.1 == 95)
        service.reject = false
        phone.sendTelegramText("OK", fromDraft: false)
        while phone.sendingText { await Task.yield() }
        precondition(phone.replyID == nil && phone.draft == "keep" && service.attempts.last?.1 == 95)

        let android = AndroidComposer()
        android.draft = "typed reply"
        android.replyID = 95
        for rows in [[], [Message(id: 95, chatId: 23)], [Message(id: 95, canReply: false)]] {
            android.model.activeChatMessages = rows
            android.sendText(android.draft, fromDraft: true)
            while android.sendingText { await Task.yield() }
            precondition(android.replyID == 95 && !android.draft.isEmpty && PlatformTelegram.targets.isEmpty)
        }
        android.model.activeChatMessages = [Message(id: 95)]
        android.model.activeChatId = 23
        android.sendText(android.draft, fromDraft: true)
        while android.sendingText { await Task.yield() }
        precondition(PlatformTelegram.targets.isEmpty)
        android.model.activeChatId = 22
        android.sendText(android.draft, fromDraft: true)
        while android.sendingText { await Task.yield() }
        precondition(android.replyID == 95 && !android.draft.isEmpty)
        PlatformTelegram.accept = true
        android.sendText("Quick", fromDraft: false)
        while android.sendingText { await Task.yield() }
        precondition(android.replyID == nil && android.draft == "typed reply")
        android.sendText(android.draft, fromDraft: true)
        while android.sendingText { await Task.yield() }
        precondition(PlatformTelegram.targets == [95, 95, 0] && android.draft.isEmpty)
        print("PASS Android and iPhone Telegram reply targets, deletion, chat changes and quick replies")

        let watch = WatchComposer()
        watch.submitText("reply", replyingTo: 123)
        watch.submitText("duplicate", replyingTo: nil)
        while watch.sendingText { await Task.yield() }
        precondition(watch.failedText == "reply" && watch.failedReplyId == 123 && watch.showSendFailure)
        precondition(HapticService.sent == 0 && HapticService.failed == 1)
        watch.sendService = service
        watch.submitText(watch.failedText!, replyingTo: watch.failedReplyId)
        while watch.sendingText { await Task.yield() }
        precondition(watch.failedText == nil && watch.failedReplyId == nil)
        precondition(service.attempts.last?.1 == 123 && HapticService.sent == 1)
        service.reject = true
        watch.submitText("second", replyingTo: nil)
        while watch.sendingText { await Task.yield() }
        precondition(watch.failedText == "second" && watch.failedReplyId == nil)
        watch.discardFailedText()
        precondition(watch.failedText == nil && HapticService.sent == 1)
        watch.deletedMessageIDs.insert(123)
        let prior = service.attempts.count
        watch.submitText("unsent", replyingTo: 123)
        precondition(service.attempts.count == prior && watch.failedReplyId == 123 && watch.failedText == "unsent")
        service.reject = false
        watch.submitText("unsent", replyingTo: nil)
        while watch.sendingText { await Task.yield() }
        precondition(service.attempts.count == prior + 1 && service.attempts.last?.1 == nil && watch.failedText == nil)
        let pending = Message(id: 100)
        let failed = Message(id: 101, stateStyle: .failed)
        let chat = PhoneDelivery()
        chat.replaceSentMessage(oldId: 100, with: failed)
        chat.upsert(pending)
        precondition(chat.messages.count == 1 && chat.messages.first?.stateStyle == .failed)
        chat.messages = [pending, failed]
        chat.replaceSentMessage(oldId: 100, with: failed)
        precondition(chat.messages.map(\.id) == [101])
        let wrist = WatchDelivery()
        wrist.messages = [pending]
        wrist.finishSending(Message(id: 101, chatId: 23), oldID: 100, state: .failed)
        precondition(wrist.messages.first?.stateStyle == .sending && wrist.deletedMessageIDs.isEmpty)
        wrist.finishSending(failed, oldID: 100, state: .failed)
        precondition(wrist.messages.first?.stateStyle == .failed && wrist.messages.first?.id == 101)
        wrist.finishSending(Message(id: 103), oldID: 102, state: .delivered)
        while wrist.messages.count < 2 { await Task.yield() }
        wrist.insertMessage(at: .last, message: Message(id: 102))
        precondition(wrist.messages.map(\.id) == [101, 103] && wrist.messages.last?.stateStyle == .delivered)
        for chat in [Int64(23), 22] {
            wrist.updateChatReadOutbox(.init(chatId: chat, lastReadOutboxMessageId: 103))
            wrist.updateChatBlockList(.init(chatId: chat, blockList: "blocked"))
            wrist.updateMessageInteractionInfo(.init(chatId: chat, messageId: 103,
                interactionInfo: .init(reactions: .init(reactions: ["heart"]))))
            precondition(wrist.messages.last?.stateStyle == (chat == 22 ? .seen : .delivered))
            precondition(wrist.isChatBlocked == (chat == 22))
            precondition(wrist.messages.last?.reactions == (chat == 22 ? ["heart"] : []))
        }
        print("PASS Telegram late failures, chat isolation and out-of-order delivery")
        print("PASS Telegram composer acceptance, rejection, draft changes, duplicate taps and Watch reply recovery")
    }
}
