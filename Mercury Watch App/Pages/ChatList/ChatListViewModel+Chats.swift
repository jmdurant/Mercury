//
//  LoginViewModel.swift
//  Mercury Watch App
//
//  Created by Marco Tammaro on 02/11/24.
//

import Foundation
import TDLibKit
import SwiftUI

extension ChatListViewModel {
    
    /// This function will download the chat data and gives back their IDs
    func loadChatIds(limit: Int = 10) async -> [Int64] {
        let chatList = folder.chatList
        
        do {
            let result = try await TDLibManager.shared.client?.getChats(
                chatList: chatList,
                limit: limit
            )
            self.logger.log(result)
            return result?.chatIds ?? []
        } catch {
            self.logger.log(error, level: .error)
        }
        
        return []
    }
    
    static func chatCellModelFrom(_ chat: Chat, position: ChatPosition) async -> ChatCellModel {
        let identity = await chat.listIdentity()
        let date = Date(fromUnixTimestamp: chat.lastMessage?.date ?? 0)
        var avatar = chat.toAvatarModel()
        avatar.userId = chat.listUserID
        avatar.letters = String(identity.title.prefix(1))

        var messageStyle: ChatCellModel.MessageStyle?
        if let reason = identity.filterReason {
            messageStyle = .message(AttributedString(reason))
        } else if !chat.isSecretConversation, let message = chat.lastMessage, !message.hidesPreview {
            var preview = message.description
            if chat.isGroup, let name = await message.senderId.username() {
                var sender = AttributedString(name + ": ")
                sender.foregroundColor = .white
                preview = sender + preview
            }
            messageStyle = .message(preview)
        }

        var unreadBadgeStyle: ChatCellModel.UnreadStyle? = nil
        if chat.unreadMentionCount != 0 {
            unreadBadgeStyle = .mention
        } else if chat.unreadReactionCount != 0 {
            unreadBadgeStyle = .reaction
        } else if chat.unreadCount != 0 {
            unreadBadgeStyle = .message(count: chat.unreadCount)
        }
        
        return ChatCellModel(
            id: chat.id,
            position: position.order.rawValue,
            title: identity.title,
            time: date.stringDescription,
            avatar: avatar,
            isMuted: chat.notificationSettings.muteFor != 0,
            isPinned: position.isPinned,
            isSecretChat: chat.isSecretConversation,
            filterReason: identity.filterReason,
            supergroupID: chat.listSupergroupID,
            messageStyle: messageStyle,
            unreadBadgeStyle: unreadBadgeStyle
        )
    }
}
