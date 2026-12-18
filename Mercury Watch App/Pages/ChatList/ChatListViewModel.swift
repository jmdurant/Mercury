//
//  LoginViewModel.swift
//  Mercury Watch App
//
//  Created by Marco Tammaro on 02/11/24.
//

import Foundation
import TDLibKit
import SwiftUI

@Observable
class ChatListViewModel: TDLibViewModel {
    
    var folder: ChatFolder
    
    var chats: [ChatCellModel] = []
    @ObservationIgnored private var refreshes: [Int64: Task<Void, Never>] = [:]
    @ObservationIgnored private var changesDuringLoad: Set<Int64>? = []
    var isLoading: Bool = false
    var showNewMessage: Bool = false
    var showNewSecretChat: Bool = false
    
    init(folder: ChatFolder) {
        self.folder = folder
        super.init()
        
        self.initChatList()
    }
    
    func didPressPin(on chat: ChatCellModel) {
        guard let id = chat.id else { return }
        pinChat(id, isPinned: chat.isPinned)
    }
    
    func didPressMute(on chat: ChatCellModel) {
        guard let id = chat.id else { return }
        muteChat(id)
    }
    
    func didPressOnNewMessage() {
        self.showNewMessage = true
    }
    
    override func updateHandler(update: Update) {
        super.updateHandler(update: update)
        
        DispatchQueue.main.async {
            if let change = TelegramChatListChange(update, in: self.folder.chatList) {
                self.apply(change)
                return
            }
            switch update {

            // Chat metadata update
            case .updateUserStatus(let update):
                self.updateUserStatus(update)
            case .updateChatPhoto(let update):
                self.updateChatPhoto(update)
            case .updateChatNotificationSettings(let update):
                self.updateChatNotificationSettings(update)

            // Chat Counters update
            case .updateChatReadInbox(let update):
                self.updateCounters(chatId: update.chatId, unreadCount: update.unreadCount)
            case .updateChatUnreadMentionCount(let update):
                self.updateCounters(chatId: update.chatId, mentionCount: update.unreadMentionCount)
            case .updateChatUnreadReactionCount(let update):
                self.updateCounters(chatId: update.chatId, reactionCount: update.unreadReactionCount)
            case .updateMessageUnreadReactions(let update):
                self.updateCounters(chatId: update.chatId, reactionCount: update.unreadReactionCount)

            // Chat Action update
            case .updateChatAction(let update):
                self.updateChatAction(update)
              
            default:
                break
            }
        }
    }
    func initChatList() {
        Task { @MainActor in
            isLoading = true
            let ids = await loadChatIds()
            // A removal or refresh can arrive while getChats is suspended.
            let pending = ids.filter { changesDuringLoad?.contains($0) != true }
            changesDuringLoad = nil
            let tasks = pending.map { refreshChat($0) }
            for task in tasks { await task.value }
            isLoading = false
        }
    }

    @MainActor
    private func apply(_ change: TelegramChatListChange) {
        switch change {
        case .remove(let id):
            changesDuringLoad?.insert(id)
            refreshes.removeValue(forKey: id)?.cancel()
            chats.removeAll { $0.id == id }
        case .refresh(let id):
            changesDuringLoad?.insert(id)
            refreshChat(id)
        case .user(let id):
            for row in chats where row.avatar.userId == id {
                if let chatID = row.id { refreshChat(chatID) }
            }
        case .supergroup(let id):
            for row in chats where row.supergroupID == id {
                if let chatID = row.id { refreshChat(chatID) }
            }
        }
    }

    // Only the latest request for a chat may publish a row. In particular,
    // never start another lookup when a zero position arrives for a missing row.
    @MainActor @discardableResult
    private func refreshChat(_ id: Int64) -> Task<Void, Never> {
        refreshes[id]?.cancel()
        let list = folder.chatList
        let task = Task { @MainActor [weak self] in
            defer { if !Task.isCancelled { self?.refreshes[id] = nil } }
            guard !Task.isCancelled,
                  let chat = try? await TDLibManager.shared.client?.getChat(chatId: id),
                  !Task.isCancelled else { return }
            guard let position = chat.positions.activePosition(in: list) else {
                self?.chats.removeAll { $0.id == id }
                return
            }
            var row = await Self.chatCellModelFrom(chat, position: position)
            guard let self, !Task.isCancelled else { return }
            if let index = chats.firstIndex(where: { $0.id == id }) {
                row.avatar.isOnline = chats[index].avatar.isOnline
                chats[index] = row
            } else {
                chats.append(row)
            }
            chats.sort { ($0.position ?? 0, $0.id ?? 0) > ($1.position ?? 0, $1.id ?? 0) }
        }
        refreshes[id] = task
        return task
    }

    private func pinChat(_ chatId: Int64, isPinned: Bool) {
        let index = self.chats.firstIndex { c in c.id == chatId }
        guard let index, index != -1 else { return }
        
        let newValue = !isPinned
        let list = self.folder.chatList
        
        withAnimation {
            self.chats[index].isPinned = newValue
        }
        
        Task.detached {
            do {
                try await TDLibManager.shared.client?.toggleChatIsPinned(
                    chatId: chatId,
                    chatList: list,
                    isPinned: newValue
                )
                self.logger.log("IsPinned updated")
                
            } catch {
                self.logger.log(error, level: .error)
            }
        }
        
    }
    
    private func muteChat(_ chatId: Int64) {
        Task.detached {
            do {
                
                guard let chat = try await TDLibManager.shared.client?.getChat(chatId: chatId)
                else { return }
                
                let currentNotificationSettings = chat.notificationSettings
                let currentIsMuted = currentNotificationSettings.muteFor != 0
                
                let oneHour = 60 * 60
                let oneDay = 24 * oneHour
                let oneYear = oneDay * 365
                
                /// A value of 0 mens unmute
                let unmute = 0
                /// A values above 366 days means mute forever
                let foreverMute = oneYear + (oneDay * 2)
                
                let newNotificationSettings = currentNotificationSettings.copyWith(
                    muteFor: currentIsMuted ? unmute : foreverMute
                )
                
                try await TDLibManager.shared.client?.setChatNotificationSettings(
                    chatId: chat.id,
                    notificationSettings: newNotificationSettings
                )
                
                await MainActor.run {
                    let index = self.chats.firstIndex { c in c.id == chatId }
                    guard let index, index != -1 else { return }
                    
                    withAnimation {
                        self.chats[index].isMuted = !currentIsMuted
                    }
                }
                
                self.logger.log("Notification settings updated")
                
            } catch {
                self.logger.log(error, level: .error)
            }
            
        }

    }
}

// MARK: - Mock
@Observable
class ChatListViewModelMock: ChatListViewModel {
    init() {
        super.init(folder: .main)
        
        self.chats = [
            .init(
                id: 0,
                title: "Alessandro",
                time: "10:09",
                avatar: .alessandro,
                isMuted: false,
                isPinned: false,
                messageStyle: .message("Manage multiple chats and folders 📁"),
                unreadBadgeStyle: .message(count: 3)
            ),
            .init(
                id: 1,
                title: "Marco",
                time: "09:41",
                avatar: .marco,
                isMuted: false,
                isPinned: false,
                messageStyle: .action("is typing")
            ),
        ]
    }
    
    override func connectionStateUpdate(state: ConnectionState) {}
    override func updateHandler(update: Update) {}
    override func initChatList() {}
}
