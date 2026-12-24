//
//  ChatDetailViewModel+Updates.swift
//  Mercury
//
//  Created by Marco Tammaro on 08/11/24.
//

import SwiftUI
import TDLibKit

extension ChatDetailViewModel {
    func updateNewMessage(_ update: UpdateNewMessage) {
        
        let chatId = update.message.chatId
        let messageData = update.message
        
        guard chatId == self.chatId else { return }
        
        // A message with same ID already exist, its updates will
        // be managed by itself, no need to insert a new one
        if messages.contains(where: { $0.id == messageData.id }) {
            return
        }
        
        Task.detached {
            let message = await self.messageModelFrom(messageData)

            await MainActor.run {
                self.insertMessage(at: .last, message: message)
                if !message.isOutgoing {
                    HapticService.messageReceived()
                }
            }
        }
    }
    
    @MainActor
    func updateDeleteMessages(_ update: UpdateDeleteMessages) {
        
        let chatId = update.chatId
        let messageIds = update.messageIds
        
        guard chatId == self.chatId, update.isPermanent || !update.fromCache else { return }
        deletedMessageIDs.formUnion(messageIds)
        
        withAnimation {
            self.messages.removeAll(where: { messageIds.contains($0.id) })
            for index in messages.indices {
                if let original = messages[index].reply?.originalID, messageIds.contains(original) {
                    messages[index].reply = .unavailable
                }
            }
        }
    }
    
    func updateUserStatus(_ update: UpdateUserStatus) {
        
        let userId = update.userId
        let status = update.status
        
        Task.detached {
            do {
                
                guard let chat = try await TDLibManager.shared.client?.getChat(chatId: self.chatId)
                else { return }
                
                var chatUserId: Int64? = nil
                if case .chatTypePrivate(let data) = chat.type {
                    chatUserId = data.userId
                }
                
                guard userId == chatUserId else { return }
                
                await MainActor.run {
                    switch status {
                    case .userStatusOnline(_):
                        self.avatar?.isOnline = true
                    case .userStatusOffline(_):
                        self.avatar?.isOnline = false
                    default:
                        break
                    }
                }
                
            } catch {
                self.logger.log(error, level: .error)
            }
        }
    }
    
    @MainActor
    func updateMessageSendFailed(_ update: UpdateMessageSendFailed) {
        finishSending(update.message, oldID: update.oldMessageId, state: .failed)
    }

    @MainActor
    func updateMessageSendSucceeded(_ update: UpdateMessageSendSucceeded) {
        finishSending(update.message, oldID: update.oldMessageId, state: .delivered)
    }

    @MainActor
    private func finishSending(_ message: Message, oldID: Int64, state: MessageModel.StateStyle) {
        guard message.chatId == chatId else { return }
        if oldID != message.id { deletedMessageIDs.insert(oldID) }
        guard !deletedMessageIDs.contains(message.id) else { return }
        if let index = messages.firstIndex(where: { $0.id == message.id }) {
            messages[index].stateStyle = state
            if oldID != message.id { messages.removeAll { $0.id == oldID } }
        } else if let index = messages.firstIndex(where: { $0.id == oldID }) {
            messages[index].id = message.id
            messages[index].stateStyle = state
        } else {
            // The async conversion of the pending message can finish after this event.
            Task { @MainActor in
                var row = await messageModelFrom(message)
                row.stateStyle = state
                if !messages.contains(where: { $0.id == row.id }) {
                    insertMessage(at: .last, message: row)
                }
            }
        }
    }

    @MainActor
    func updateMessageInteractionInfo(_ update: UpdateMessageInteractionInfo) {
        guard update.chatId == chatId else { return }
        let messageId = update.messageId
        
        let index = self.messages.firstIndex(where: { $0.id == messageId })
        guard let index, index != -1 else { return }
        
        withAnimation {
            if let reactions = update.interactionInfo?.reactions?.reactions {
                self.messages[index].reactions = self.reactionsModelFrom(reactions)
                HapticService.reactionReceived()
            } else {
                self.messages[index].reactions = []
            }
        }
    }
    
    func updateMessageContent(messageId: Int64) {
        
        guard messages.contains(where: { $0.id == messageId || $0.reply?.originalID == messageId }) else { return }
        Task { @MainActor in
            do {
                guard let data = try await TDLibManager.shared.client?.getMessage(chatId: chatId, messageId: messageId),
                      data.chatId == chatId else { return }
                var row = await messageModelFrom(data)
                guard !deletedMessageIDs.contains(messageId) else { return }
                if let target = row.reply?.originalID, deletedMessageIDs.contains(target) {
                    row.reply = .unavailable
                }
                withAnimation {
                    if let index = messages.firstIndex(where: { $0.id == messageId }) {
                        messages[index] = row
                    }
                    for i in messages.indices where messages[i].reply?.originalID == messageId {
                        if data.hidesPreview || data.protectAttachment || data.mediaSpoiler ||
                            !data.canBeSaved || isSecretChat {
                            messages[i].reply = .unavailable
                        } else {
                            messages[i].reply?.text = data.description
                        }
                    }
                }
            } catch {
                logger.log(error, level: .error)
            }
        }
    }

    @MainActor
    func updateChatReadOutbox(_ update: UpdateChatReadOutbox) {
        guard update.chatId == chatId else { return }
        let latestReadMessageId = update.lastReadOutboxMessageId
        
        for (index, message) in self.messages.enumerated() {
            if message.stateStyle == .delivered && message.id <= latestReadMessageId {
                withAnimation {
                    self.messages[index].stateStyle = .seen
                }
            }
        }
    }
    
    func updateChatBlockList(_ list: UpdateChatBlockList) {
        guard list.chatId == chatId else { return }
        self.isChatBlocked = list.blockList != nil
    }

    @MainActor
    func updateSecretChatState(_ secretChat: SecretChat) {
        switch secretChat.state {
        case .secretChatStatePending:
            self.secretChatState = "Waiting for key exchange..."
        case .secretChatStateReady:
            self.secretChatState = nil
        case .secretChatStateClosed:
            self.secretChatState = "Secret chat closed"
        }
    }
}
