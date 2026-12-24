//
//  LoginViewModel.swift
//  Mercury Watch App
//
//  Created by Marco Tammaro on 02/11/24.
//

import Foundation
import TDLibKit
import AgentCore
import SwiftUI

@Observable
class ChatDetailViewModel: TDLibViewModel {
    
    enum InsertAt { case first, last, index(_ value: Int)}
    
    var deletedMessageIDs = Set<Int64>()
    var chatId: Int64
    
    var chatName: String?
    var canMatchByTitle = false
    var canLink = false
    var isLoadingInitialMessages: Bool = false
    var isLoadingMoreMessages: Bool = false
    var historyCursor: Int64 = 0
    var historyEnded = false
    var historyFailed = false
    
    var showAudioMessageView: Bool = false
    var showStickersView: Bool = false {
        didSet {
            if !showStickersView {
                self.chatAction = nil
            }
        }
    }
    var showOptionsView: Bool = false
    var showChatInfoView: Bool = false
    var showLocationView: Bool = false
    @ObservationIgnored weak var activeSearch: TelegramSearch?
    var showSearchView: Bool = false
    var showQuickReply: Bool = false
    var showPTTView: Bool = false

    var canSendVoiceNotes: Bool?
    var canSendText: Bool?
    var canSendStickers: Bool?
    
    var messages: [MessageModel] = []
    var selectedMessage: MessageModel?
    var avatar: AvatarModel?
    
    var sendService: SendMessageService?
    var lastReadInboxMessageId: Int64?
    
    var sendingText = false
    var failedText: String?
    var failedReplyId: Int64?
    var showSendFailure = false
    var chatAction: ChatAction?
    var chatActionTimer: Timer?
    
    var chatType: ChatType?
    var isChatBlocked: Bool = false
    var isSecretChat: Bool { if case .chatTypeSecret = chatType { return true } else { return false } }
    var secretChatState: String?
    var isAssistantChat: Bool = false
    var autoDelete = 0
    var savingTimer = false
    var timerFailed = false
    var reactionFailed = false
    var showAutoDeleteDialog: Bool = false
    
    init(chatId: Int64) {
        self.chatId = chatId
        super.init()
        
        self.chatActionTimer = Timer.scheduledTimer(
            withTimeInterval: 1,
            repeats: true,
            block: { [weak self] _ in
                guard let self else { return }
                self.setChatAction(self.chatAction)
            }
        )
        
        self.loadChatData()
    }
    
    deinit {
        chatActionTimer?.invalidate()
        chatActionTimer = nil
    }
    
    func loadChatData() {
        
        self.isLoadingInitialMessages = true
        
        Task.detached(priority: .high) {
            do {
             
                guard let chat = try await TDLibManager.shared.client?.getChat(chatId: self.chatId)
                else { throw CancellationError() }
                
                var initialSecret: SecretChat?
                if case .chatTypeSecret(let info) = chat.type {
                    initialSecret = try? await TDLibManager.shared.client?.getSecretChat(secretChatId: info.secretChatId)
                }
                let secret = initialSecret
                let identity = await chat.listIdentity()
                await MainActor.run {
                    self.sendService = SendMessageService(chat: chat)
                    self.chatName = identity.title
                    self.canMatchByTitle = identity.canMatchByTitle
                    self.canLink = !chat.isSecretConversation && identity.filterReason == nil
                    self.canSendVoiceNotes = chat.permissions.canSendVoiceNotes
                    self.canSendText = chat.permissions.canSendBasicMessages
                    self.canSendStickers = chat.permissions.canSendOtherMessages
                    self.lastReadInboxMessageId = chat.lastReadInboxMessageId
                    self.avatar = chat.toAvatarModel()
                    self.avatar?.letters = String(identity.title.prefix(1))
                    self.chatType = chat.type
                    self.isChatBlocked = chat.blockList != nil
                    self.isAssistantChat = !chat.isSecretConversation && AutoResponderStore.isAssistantChat(chat.id)
                    if chat.isSecretConversation {
                        self.secretChatState = "Waiting for key exchange…"
                        if let secret { self.updateSecretChatState(secret) }
                    }
                    self.autoDelete = chat.messageAutoDeleteTime
                }
                
                await self.loadHistoryPage()
                await MainActor.run { self.isLoadingInitialMessages = false }
            } catch {
                self.logger.log(error, level: .error)
                await MainActor.run {
                    self.historyFailed = true
                    self.isLoadingInitialMessages = false
                }
            }
        }
    }

    override func updateHandler(update: Update) {
        super.updateHandler(update: update)
        DispatchQueue.main.async {
            switch update {
            case .updateUserStatus(let update):
                self.updateUserStatus(update)
            case .updateNewMessage(let update):
                self.updateNewMessage(update)
            case .updateDeleteMessages(let update):
                self.updateDeleteMessages(update)
            case .updateMessageSendFailed(let update):
                self.updateMessageSendFailed(update)
            case .updateMessageSendSucceeded(let update):
                self.updateMessageSendSucceeded(update)
            case .updateMessageContent(let update) where update.chatId == self.chatId:
                self.activeSearch?.invalidate(update.messageId)
                self.updateMessageContent(messageId: update.messageId)
            case .updateMessageInteractionInfo(let update):
                self.updateMessageInteractionInfo(update)
            case .updateChatReadOutbox(let update):
                self.updateChatReadOutbox(update)
            case .updateMessageContentOpened(let update) where update.chatId == self.chatId:
                self.updateMessageContent(messageId: update.messageId)
            case .updateChatBlockList(let list):
                self.updateChatBlockList(list)
            case .updateChatMessageAutoDeleteTime(let timer) where timer.chatId == self.chatId:
                self.autoDelete = timer.messageAutoDeleteTime
            case .updateSecretChat(let update):
                guard case .chatTypeSecret(let info) = self.chatType,
                      info.secretChatId == update.secretChat.id else { return }
                self.updateSecretChatState(update.secretChat)
            default:
                break
            }
        }
    }
     
    /// Do not call this function manually, it is periodically called from a task
    fileprivate func setChatAction(_ action: ChatAction?) {
        Task.detached(priority: .background) {
            do {
                try await TDLibManager.shared.client?.sendChatAction(
                    action: action,
                    businessConnectionId: nil,
                    chatId: self.chatId,
                    topicId: nil
                )
            } catch {
                self.logger.log(error, level: .error)
            }
        }
    }
    
    public func getProfileDetailPageType() -> ProfileDetailPageType? {
        
        switch self.chatType {
        case .chatTypePrivate(let chatTypePrivate):
            return .user(userId: chatTypePrivate.userId)
            
        case .chatTypeBasicGroup(let basicGroupId):
            return .basicGroup(
                groupId: basicGroupId.basicGroupId,
                chatId: self.chatId
            )
            
        case .chatTypeSupergroup(let superGroupId):
            return .superGroup(
                groupId: superGroupId.supergroupId,
                chatId: self.chatId
            )
            
        case .chatTypeSecret(let secretChat):
            return .user(userId: secretChat.userId)

        default:
            return nil
        }
    }
    
    func setAutoDelete(_ seconds: Int) {
        guard !savingTimer, let sendService else { return }
        savingTimer = true
        Task { @MainActor in
            defer { savingTimer = false }
            do {
                try await sendService.setAutoDeleteTime(seconds)
                autoDelete = seconds
            } catch { timerFailed = true }
        }
    }

    public func unblockUser() {
        if case .chatTypePrivate(let chatTypePrivate) = self.chatType {
            let userId = chatTypePrivate.userId
            Task.detached {
                try await TDLibManager.shared.client?.setMessageSenderBlockList(
                    blockList: nil,
                    senderId: .messageSenderUser(.init(userId: userId))
                )
            }
        }
    }
    
}


// MARK: - Mock
@Observable
class ChatDetailViewModelMock: ChatDetailViewModel {
    init() {
        super.init(chatId: 0)
        canSendText = true
        canSendVoiceNotes = true
        canSendStickers = true
        
        chatName = "Houston"
        avatar = .huston()
        
        sendService = SendMessageServiceMock(insertMessage)
    }
    
    func insertMessage(_ msg: MessageModel.MessageContent) {
        self.messages.append(.mock(
            id: self.messages.count,
            content: msg
        ))
    }
    
    override func loadChatData() {
        self.messages = [
            .init(
                id: 0,
                isSenderHidden: true,
                date: .iPhonePresentationDate,
                isOutgoing: false,
                content: .text("Hello World 👋")
            ),
            .init(
                id: 1,
                isSenderHidden: true,
                date: .iPhonePresentationDate,
                isOutgoing: false,
                content: .text("Landed on Mercury? 👽")
            ),
            .init(
                id: 2,
                isSenderHidden: true,
                date: .appleWatchPresentationDate,
                isOutgoing: true,
                content: .stickerImage(model: .init(emoji: "", getImage: {
                    return UIImage(named: "sticker-alien")
                }))
            )
        ]
        
        if let player = PlayerServiceMock() {
            self.messages.append (
                .init(
                    id: 3,
                    isSenderHidden: true,
                    date: .iPhonePresentationDate,
                    isOutgoing: true,
                    content: .voiceNote(model: .init(getPlayer: { return player }))
                )
            )
        }
        
            
    }
    
    override public func getProfileDetailPageType() -> ProfileDetailPageType? {
        return .user(userId: 0)
    }
    
    override func setChatAction(_ action: ChatAction?) {}
}
