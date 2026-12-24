//
//  ChatDetailViewModel+Interactions.swift
//  Mercury Watch App
//
//  Created by Marco Tammaro on 08/11/24.
//

import SwiftUI

extension ChatDetailViewModel {
    @MainActor func onPressLoadMore(_ proxy: ScrollViewProxy) {
        guard !isLoadingInitialMessages, !isLoadingMoreMessages else { return }
        if sendService == nil { loadChatData(); return }
        let anchor = messages.first?.id
        Task {
            await loadHistoryPage()
            if let anchor, messages.first?.id != anchor {
                proxy.scrollTo(anchor, anchor: .top)
            }
        }
    }

    func onPressAvatar() {
        self.showChatInfoView = true
    }
    
    func onPressTextInsert(replyingTo replyId: Int64? = nil) {
        guard !sendingText else { return }
        guard failedText == nil else { showSendFailure = true; return }
        guard let controller = WKApplication.shared().visibleInterfaceController else { return }
        chatAction = .chatActionTyping
        controller.presentTextInputController(withSuggestions: [], allowedInputMode: .allowEmoji) { result in
            self.chatAction = nil
            guard let text = (result as? [String])?.first,
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            self.submitText(text, replyingTo: replyId)
        }
    }

    func submitText(_ text: String, replyingTo replyId: Int64?) {
        guard !sendingText else { return }
        if let replyId, deletedMessageIDs.contains(replyId) {
            failedText = text
            failedReplyId = replyId
            showSendFailure = true
            HapticService.actionFailed()
            return
        }
        sendingText = true
        Task { @MainActor in
            defer { sendingText = false }
            do {
                guard let sendService else { throw URLError(.notConnectedToInternet) }
                try await sendService.sendTextMessage(text, replyingTo: replyId)
                discardFailedText()
                HapticService.messageSent()
            } catch {
                failedText = text
                failedReplyId = replyId
                showSendFailure = true
                HapticService.actionFailed()
            }
        }
    }

    func discardFailedText() {
        failedText = nil
        failedReplyId = nil
    }

    func onPressVoiceRecording() {
        self.chatAction = .chatActionRecordingVoiceNote
        self.showAudioMessageView = true
    }
    
    func onPressStickersSelection() {
        self.chatAction = .chatActionChoosingSticker
        self.showStickersView = true
    }

    func onPressLocation() {
        self.chatAction = .chatActionChoosingLocation
        self.showLocationView = true
    }
    
    func onDoubleTapReact() {
        let action = AutoResponderStore.doubleTapAction

        switch action {
        case .thumbsUp, .heart, .fire:
            guard let lastReceived = messages.last(where: { !$0.isOutgoing }),
                  let emoji = action.emoji else { return }
            guard let sendService else { return }
            Task { @MainActor in
                do {
                    try await sendService.changeReaction(chatId: chatId, messageId: lastReceived.id, emoji: emoji, remove: false)
                    HapticService.reactionReceived()
                } catch {
                    HapticService.actionFailed()
                    reactionFailed = true
                }
            }

        case .markRead:
            Task {
                try? await TDLibManager.shared.client?.openChat(chatId: chatId)
                try? await TDLibManager.shared.client?.closeChat(chatId: chatId)
            }
            HapticService.messageSent()

        case .quickReply:
            showQuickReply = true
            HapticService.messageSent()
        }
    }

    func onDublePressOf(_ message: MessageModel) {
        selectedMessage = message
        showOptionsView = true
    }
    
    func onMessageListAppear(_ proxy: ScrollViewProxy) {
        #warning("disabling automatic scroll until future development")
        return
        guard let lastReadInboxMessageId else { return }
        
        // Scroll to the first unread message
        for message in messages {
            
            if case .pill(_,_) = message.content { continue }
            
            if message.id >= lastReadInboxMessageId {
                proxy.scrollTo(message.id)
                break
            }
        }
    }
    
    func onOpenChat() {
        chatAction = nil
        Task.detached(priority: .background) {
            do {
                try await TDLibManager.shared.client?.openChat(chatId: self.chatId)
            } catch {
                self.logger.log(error, level: .error)
            }
        }
    }
    
    func onCloseChat() {
        Task.detached(priority: .background) {
            do {
                try await TDLibManager.shared.client?.closeChat(chatId: self.chatId)
            } catch {
                self.logger.log(error, level: .error)
            }
        }
    }
    
    func onMessageAppear(_ message: MessageModel) {
        
        // Pill messages doesn't need to be marked as seen
        if case .pill(_,_) = message.content { return }
        
        Task.detached(priority: .background) {
            do {
                try await TDLibManager.shared.client?.viewMessages(
                    chatId: self.chatId,
                    forceRead: true,
                    messageIds: [message.id],
                    source: nil
                )
            } catch {
                self.logger.log(error, level: .error)
            }
        }
    }
    
}
