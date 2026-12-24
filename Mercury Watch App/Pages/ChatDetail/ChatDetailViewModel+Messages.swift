//
//  ChatDetailViewModel+Messages.swift
//  Mercury Watch App
//
//  Created by Marco Tammaro on 08/11/24.
//

import SwiftUI
import TDLibKit
import AgentCore

extension ChatDetailViewModel {
    
    @MainActor func loadHistoryPage() async {
        guard !isLoadingMoreMessages, !historyEnded else { return }
        isLoadingMoreMessages = true
        defer { isLoadingMoreMessages = false }
        let page = await TelegramHistory.messages(chat: chatId, before: historyCursor, limit: 10)
        var rows: [MessageModel] = []
        for message in page.rows {
            rows.append(await messageModelFrom(message))
        }
        guard !Task.isCancelled else { return }
        historyCursor = page.cursor
        historyFailed = page.failed
        historyEnded = page.exhausted
        for i in rows.indices {
            if let source = rows[i].reply?.originalID, deletedMessageIDs.contains(source) {
                rows[i].reply = .unavailable
            }
        }
        messages = TelegramDelivery.merge(history: rows, live: messages, retired: deletedMessageIDs)
    }

    func messageModelFrom(_ message: Message) async -> MessageModel {
        
        let date = Date(fromUnixTimestamp: message.date)
        let senderColor = Color(fromUserId: message.senderID)
        let sender = await self.senderNameFrom(message)
        let reactionsData = message.interactionInfo?.reactions?.reactions ?? []
        let reactions = reactionsModelFrom(reactionsData)
        let reply = await replyModelFrom(message.replyTo, isOutgoing: message.isOutgoing)
        let stateStyle = await stateStyleFrom(message)
        let content = await messageContentFrom(message)
        
        return MessageModel(
            id: message.id,
            sender: sender.name,
            senderColor: senderColor,
            isSenderHidden: sender.isHidden,
            date: date,
            isOutgoing: message.isOutgoing,
            reactions: reactions,
            reply: reply,
            stateStyle: stateStyle,
            content: content
        )
    }
    
    @MainActor
    func insertMessage(at: InsertAt, message: MessageModel) {
        
        guard !deletedMessageIDs.contains(message.id)
        else { return }
        
        var message = message
        if let original = message.reply?.originalID, deletedMessageIDs.contains(original) {
            message.reply = .unavailable
        }
        // if message has been already shown, update it by removing the old one
        self.messages.removeAll(where: { $0.id == message.id })
        
        withAnimation {
            switch at {
            case .first:
                self.messages.insert(message, at: 0)
            case .last:
                self.messages.append(message)
            case .index(let value):
                self.messages.insert(message, at: value)
            }
        }
    }
    
    func senderNameFrom(_ message: Message) async -> (name: String, isHidden: Bool) {
        let name: String
        var isHidden: Bool = false
        
        if message.isOutgoing {
            isHidden = true
        }
        
        let chat = try? await TDLibManager.shared.client?.getChat(chatId: message.chatId)
        if !(chat?.isGroup ?? true) {
            isHidden = true
        }
        
        switch message.senderId {
        case .messageSenderUser(let user):
            name = (try? await TDLibManager.shared.client?.getUser(userId: user.userId))?.fullName ?? ""
        case .messageSenderChat(let chat):
            name = (try? await TDLibManager.shared.client?.getChat(chatId: chat.chatId))?.title ?? ""
        }
        
        if name.isEmpty {
            isHidden = true
        }
        
        return (name, isHidden)
    }
    
    func stateStyleFrom(_ message: Message) async -> MessageModel.StateStyle? {

        if !message.isOutgoing { return nil }
        if message.deliveryFailed { return .failed }
        
        let chat = try? await TDLibManager.shared.client?.getChat(chatId: message.chatId)
        
        var state: MessageModel.StateStyle? = nil
        let lastReadMessageId = chat?.lastReadOutboxMessageId
        if message.sendingState != nil {
            state = .sending
        } else if let lastReadMessageId, message.id <= lastReadMessageId {
            state = .seen
        } else if message.isOutgoing {
            state = .delivered
        }
        
        return state
    }
    
    func reactionsModelFrom(_ reactions:  [MessageReaction]) -> [ReactionModel] {
        return reactions.compactMap { reaction in
            guard case .reactionTypeEmoji(let type) = reaction.type else { return nil }
            let emoji = type.emoji
            return ReactionModel(
                emoji: emoji,
                count: reaction.totalCount,
                isSelected: reaction.isChosen,
                recentUsers: reaction.recentSenderIds.map { sender in
                    if case .messageSenderUser(let user) = sender {
                        return user.userId
                    }
                    return 0
                }
            )
        }
    }
    
    func replyModelFrom(_ reply: MessageReplyTo?, isOutgoing: Bool) async -> ReplyModel? {
        guard case .messageReplyToMessage(let ref) = reply else { return nil }
        guard ref.chatId == chatId, ref.messageId != 0, !isSecretChat,
              let original = try? await TDLibManager.shared.client?.getMessage(chatId: chatId, messageId: ref.messageId),
              original.canBeSaved, !original.hidesPreview, !original.protectAttachment, !original.mediaSpoiler
        else { return .unavailable }
        return ReplyModel(
            color: isOutgoing ? .white : Color(fromUserId: original.senderID),
            title: await senderNameFrom(original).name,
            text: original.description,
            originalID: ref.messageId
        )
    }

    func setMessageAsOpened(_ messageId: Int64) {
        Task.detached(priority: .background) {
            do {
                try await TDLibManager.shared.client?.openMessageContent(
                    chatId: self.chatId,
                    messageId: messageId
                )
            } catch {
                self.logger.log(error, level: .error)
            }
        }
    }

   
}
