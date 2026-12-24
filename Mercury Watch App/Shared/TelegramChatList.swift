import AgentCore
import TDLibKit

extension Chat {
    var listUserID: Int64? {
        switch type {
        case .chatTypePrivate(let peer): return peer.userId
        case .chatTypeSecret(let peer): return peer.userId
        default: return nil
        }
    }

    var listSupergroupID: Int64? {
        guard case .chatTypeSupergroup(let peer) = type else { return nil }
        return peer.supergroupId
    }

    func listIdentity() async -> TelegramChatIdentity {
        let client = TDLibManager.shared.client
        let blocked = blockList == .blockListMain
        if let id = listUserID, let user = try? await client?.getUser(userId: id) {
            let status = user.verificationStatus
            return TelegramChatIdentity(
                chatID: self.id, title: title, firstName: user.firstName, lastName: user.lastName,
                username: user.usernames?.activeUsernames.first, deleted: user.type == .userTypeDeleted,
                scam: status?.isScam == true, fake: status?.isFake == true, blocked: blocked
            )
        }
        if let id = listSupergroupID, let group = try? await client?.getSupergroup(supergroupId: id) {
            let status = group.verificationStatus
            return TelegramChatIdentity(
                chatID: self.id, title: title, username: group.usernames?.activeUsernames.first,
                scam: status?.isScam == true, fake: status?.isFake == true, blocked: blocked
            )
        }
        return TelegramChatIdentity(chatID: id, title: title, blocked: blocked)
    }
}

extension Array where Element == ChatPosition {
    func activePosition(in list: ChatList) -> ChatPosition? {
        first { $0.list == list && $0.order.rawValue != 0 }
    }
}

/// A position update concerns just one list. Last-message and draft updates
/// replace all positions, even when there is no longer a last message.
enum TelegramChatListChange {
    case remove(Int64)
    case refresh(Int64)
    case user(Int64)
    case supergroup(Int64)

    init?(_ update: Update, in list: ChatList) {
        switch update {
        case .updateChatPosition(let event) where event.position.list == list:
            self = event.position.order.rawValue == 0 ? .remove(event.chatId) : .refresh(event.chatId)
        case .updateChatRemovedFromList(let event) where event.chatList == list:
            self = .remove(event.chatId)
        case .updateChatAddedToList(let event) where event.chatList == list:
            self = .refresh(event.chatId)
        case .updateChatLastMessage(let event):
            self = event.positions.activePosition(in: list) == nil ? .remove(event.chatId) : .refresh(event.chatId)
        case .updateChatDraftMessage(let event):
            self = event.positions.activePosition(in: list) == nil ? .remove(event.chatId) : .refresh(event.chatId)
        case .updateChatTitle(let event): self = .refresh(event.chatId)
        case .updateChatBlockList(let event): self = .refresh(event.chatId)
        case .updateUser(let event): self = .user(event.user.id)
        case .updateSupergroup(let event): self = .supergroup(event.supergroup.id)
        default: return nil
        }
    }
}

extension TelegramHistory {
    @MainActor
    static func messages(chat: Int64, before: Int64, limit: Int) async -> Page<Message> {
        let expected = TDLibManager.shared.client
        return await read(chat: chat, before: before, limit: limit, id: \.id, chatID: \.chatId) { cursor, size in
            guard let client = expected, client === TDLibManager.shared.client else { throw CancellationError() }
            let result = try await client.getChatHistory(chatId: chat, fromMessageId: cursor,
                                                         limit: size, offset: 0, onlyLocal: false)
            guard client === TDLibManager.shared.client else { throw CancellationError() }
            return result.messages ?? []
        }
    }
}
