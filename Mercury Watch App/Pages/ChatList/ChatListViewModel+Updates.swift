//
//  ChatListViewModel+Updates.swift
//  Mercury Watch App
//
//  Created by Marco Tammaro on 10/11/24.
//

import TDLibKit
import SwiftUI

extension ChatListViewModel {
    
    @MainActor
    func updateUserStatus(_ update: UpdateUserStatus) {
        let userId = update.userId
        let status = update.status
        
        let index = self.chats.firstIndex { c in c.avatar.userId == userId }
        guard let index, index != -1 else { return }
        
        withAnimation {
            switch status {
            case .userStatusOnline(_):
                self.chats[index].avatar.isOnline = true
            case .userStatusOffline(_):
                self.chats[index].avatar.isOnline = false
            default:
                break
            }
        }
    }
    
    func updateChatAction(_ update: UpdateChatAction) {
        
        let chatId: Int64 = update.chatId
        let sender: MessageSender = update.senderId
        let action: ChatAction = update.action
        
        guard let row = chats.first(where: { $0.id == chatId }),
              row.filterReason == nil, !row.isSecretChat else { return }
        
        Task.detached(priority: .medium) {
            do {
                guard let chat = try await TDLibManager.shared.client?.getChat(chatId: chatId)
                else { return }
                
                var messageStyle: ChatCellModel.MessageStyle? = nil
                
                // Check if action is available
                if let action = action.description {
                    
                    var action = action
                    if chat.isGroup,
                       let username = await sender.username(),
                       let name = username.split(separator: " ").first {
                        let attributedName = AttributedString(name)
                        let attributedAction = AttributedString(" is ") + action
                        action = attributedName + attributedAction
                    }
                    
                    messageStyle = .action(action)
                }
                
                // Otherwise, if available, use lastMessage as fallback
                if messageStyle == nil, let message = chat.lastMessage, !message.hidesPreview {
                    messageStyle = .message(message.description)
                }
                
                await MainActor.run { [messageStyle] in
                    guard let index = self.chats.firstIndex(where: { $0.id == chatId }),
                          self.chats[index].filterReason == nil, !self.chats[index].isSecretChat else { return }
                    
                    withAnimation {
                        self.chats[index].messageStyle = messageStyle
                    }
                }
                
            } catch {
                self.logger.log(error, level: .error)
            }
        }
    }
    
    @MainActor
    func updateChatPhoto(_ update: UpdateChatPhoto) {
        let chatId = update.chatId
        let avatarImage = update.photo?.getAsyncModel()
        
        let index = self.chats.firstIndex { c in c.id == chatId }
        guard let index, index != -1 else { return }
        
        withAnimation {
            self.chats[index].avatar.avatarImage = avatarImage
        }
    }
    
    @MainActor
    func updateCounters(
        chatId: Int64,
        reactionCount: Int? = nil,
        mentionCount: Int? = nil,
        unreadCount: Int? = nil
    ) {
        
        let index = self.chats.firstIndex { c in c.id == chatId }
        guard let index, index != -1 else { return }
        
        var badgeStyle: ChatCellModel.UnreadStyle? = nil
        if let reactionCount, reactionCount != 0 {
            badgeStyle = .reaction
        }
        else if let mentionCount, mentionCount != 0 {
            badgeStyle = .mention
        }
        else if let unreadCount, unreadCount != 0 {
            badgeStyle = .message(count: unreadCount)
        }
        
        if let badgeStyle {
            withAnimation {
                self.chats[index].unreadBadgeStyle = badgeStyle
            }
            return
        }
        
        // If no badge counter is provided, get the latest unreadCount
        Task.detached(priority: .medium) {
            
            do {
                guard let chat = try await TDLibManager.shared.client?.getChat(chatId: chatId)
                else { return }
                
                await MainActor.run {
                    guard let index = self.chats.firstIndex(where: { $0.id == chatId }) else { return }
                    withAnimation {
                        if chat.unreadCount == 0 {
                            self.chats[index].unreadBadgeStyle = nil
                        } else {
                            self.chats[index].unreadBadgeStyle = .message(count: chat.unreadCount)
                        }
                    }
                }
                
            } catch {
                self.logger.log(error, level: .error)
            }
        }
    }
    
    @MainActor
    func updateChatNotificationSettings(_ update: UpdateChatNotificationSettings) {
        let chatId = update.chatId
        let isMuted = update.notificationSettings.muteFor != 0
        
        let index = self.chats.firstIndex { c in c.id == chatId }
        guard let index, index != -1 else { return }
        
        withAnimation {
            self.chats[index].isMuted = isMuted
        }
    }
    
}
