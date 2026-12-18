//
//  SendMessageViewModel.swift
//  Mercury Watch App
//
//  Created by Marco Tammaro on 28/05/24.
//

import Foundation
import TDLibKit
import SwiftOGG
import UIKit

/// Handles taps on inline-keyboard buttons the agent/bot attaches to a
/// message, turning the chat into an interactive agent UI.
enum InlineButtonService {

    private static let logger = LoggerService(String(describing: InlineButtonService.self))

    /// Rows of buttons on a message, if any.
    static func buttons(for message: Message) -> [[InlineKeyboardButton]] {
        guard case .replyMarkupInlineKeyboard(let kb) = message.replyMarkup else { return [] }
        return kb.rows
    }

    /// Perform a button tap. Returns the bot's answer text (a toast) for
    /// callback buttons, nil for URL buttons (which just open).
    @discardableResult
    static func tap(_ button: InlineKeyboardButton, chatId: Int64, messageId: Int64) async -> String? {
        switch button.type {
        case .inlineKeyboardButtonTypeCallback(let cb):
            do {
                let answer = try await TDLibManager.shared.client?.getCallbackQueryAnswer(
                    chatId: chatId,
                    messageId: messageId,
                    payload: .callbackQueryPayloadData(.init(data: cb.data))
                )
                return answer?.text
            } catch {
                logger.log(error, level: .error)
                return nil
            }
        case .inlineKeyboardButtonTypeUrl(let u):
            if let url = URL(string: u.url) {
                await SystemActionService.open(url)
            }
            return nil
        default:
            return nil
        }
    }
}

/// Secret Chats must never inherit an agent role, even if chat metadata is
/// missing or an older build saved a role for the same chat.
extension Chat {
    var isSecretConversation: Bool {
        if case .chatTypeSecret = type { return true }
        return false
    }

    func regularPeer() async -> Int64? {
        guard case .chatTypePrivate(let peer) = type,
              let client = TDLibManager.shared.client,
              let me = try? await client.getMe(), me.id != peer.userId,
              let user = try? await client.getUser(userId: peer.userId),
              case .userTypeRegular = user.type else { return nil }
        return peer.userId
    }
}

extension Message {
    var hidesPreview: Bool { selfDestructType != nil || autoDeleteIn > 0 }

    // The ordinary gallery and player can cache and replay. Never feed them
    // single-use attachments or protected media that need a timed viewer.
    var protectAttachment: Bool {
        switch content {
        case .messageText: return false
        case .messagePhoto(let photo): return photo.isSecret || selfDestructType != nil
        default: return selfDestructType != nil
        }
    }
}

/// TDLib may still need a staged file after accepting a send. Retain only
/// app-created paths until the corresponding terminal update. The update and
/// send result can arrive in either order.
actor TelegramUploadFiles {
    static let shared = TelegramUploadFiles()
    private struct Key: Hashable {
        let chat: Int64
        let message: Int64
    }
    private var pending: [Key: URL] = [:]
    private var early: [Key] = []

    func register(_ file: URL, message: Message) {
        let key = Key(chat: message.chatId, message: message.id)
        if let index = early.firstIndex(of: key) {
            early.remove(at: index)
        } else if message.sendingState != nil {
            pending[key] = file
            return
        }
        try? FileManager.default.removeItem(at: file)
    }

    func finish(chat: Int64, temporaryID: Int64) {
        let key = Key(chat: chat, message: temporaryID)
        if let file = pending.removeValue(forKey: key) {
            try? FileManager.default.removeItem(at: file)
        } else {
            early.append(key)
            if early.count > 128 { early.removeFirst() }
        }
    }
}

class SendMessageService {

    let chat: Chat?
    let logger: LoggerService

    init(chat: Chat?) {
        self.chat = chat
        self.logger = LoggerService(SendMessageService.self)
    }

    func setAutoDeleteTime(_ seconds: Int) async throws {
        guard let chat, let client = TDLibManager.shared.client else { throw VoiceNoteError.unavailable }
        _ = try await client.setChatMessageAutoDeleteTime(chatId: chat.id, messageAutoDeleteTime: seconds)
    }

    func sendTextMessage(_ text: String) {
        
        let formattedText: FormattedText = .init(entities: [], text: text)
        let message: InputMessageText = .init(clearDraft: true, linkPreviewOptions: nil, text: formattedText)
        let messageContent: InputMessageContent = .inputMessageText(message)
        
        Task.detached {
            do {
                _ = try await TDLibManager.shared.client?.sendMessage(
                    chatId: self.chat?.id,
                    inputMessageContent: messageContent,
                    options: nil,
                    replyMarkup: nil,
                    replyTo: nil,
                    topicId: nil
                )
            } catch {
                self.logger.log(error, level: .error)
            }
        }
    }
    
    func sendReply(_ text: String, toMessageId messageId: Int64) {

        let formattedText: FormattedText = .init(entities: [], text: text)
        let message: InputMessageText = .init(clearDraft: true, linkPreviewOptions: nil, text: formattedText)
        let messageContent: InputMessageContent = .inputMessageText(message)
        let replyTo: InputMessageReplyTo = .inputMessageReplyToMessage(
            .init(checklistTaskId: 0, messageId: messageId, quote: nil)
        )

        Task.detached {
            do {
                _ = try await TDLibManager.shared.client?.sendMessage(
                    chatId: self.chat?.id,
                    inputMessageContent: messageContent,
                    options: nil,
                    replyMarkup: nil,
                    replyTo: replyTo,
                    topicId: nil
                )
            } catch {
                self.logger.log(error, level: .error)
            }
        }
    }

    func sendVoiceNote(_ filePath: URL, _ duration: Int) async throws {
        try await sendVoiceNote(filePath, duration, once: false)
    }

    func sendVoiceNote(_ filePath: URL, _ duration: Int, once: Bool) async throws {
        if once, await chat?.regularPeer() == nil { throw VoiceNoteError.unavailable }
        guard let client = TDLibManager.shared.client, let chatId = chat?.id else {
            throw VoiceNoteError.unavailable
        }

        var uploadPath = filePath
        if filePath.pathExtension == "m4a" {
            uploadPath = filePath.deletingPathExtension().appendingPathExtension("ogg")
            // A failed conversion may leave a partial file. Always regenerate it on retry.
            if FileManager.default.fileExists(atPath: uploadPath.path) {
                try FileManager.default.removeItem(at: uploadPath)
            }
            try OGGConverter.convertM4aFileToOpusOGG(src: filePath, dest: uploadPath)
        }

        let audio = InputMessageVoiceNote(
            caption: nil, duration: duration, selfDestructType: once ? .messageSelfDestructTypeImmediately : nil,
            voiceNote: .inputFileLocal(.init(path: uploadPath.path)), waveform: Data()
        )
        let message = try await client.sendMessage(
            chatId: chatId, inputMessageContent: .inputMessageVoiceNote(audio),
            options: nil, replyMarkup: nil, replyTo: nil, topicId: nil
        )
        if case .messageSendingStateFailed(let failure) = message.sendingState {
            throw VoiceNoteError.rejected(failure.error.message)
        }

        // TDLib can still be uploading its input file when sendMessage returns.
        if uploadPath != filePath { try? FileManager.default.removeItem(at: filePath) }
        await TelegramUploadFiles.shared.register(uploadPath, message: message)
    }

    private enum VoiceNoteError: LocalizedError {
        case unavailable
        case rejected(String)

        var errorDescription: String? {
            switch self {
            case .unavailable: "Open the chat and try sending again."
            case .rejected(let reason): reason
            }
        }
    }

    #if os(watchOS)
    // StickerModel is a watch-only presentation type; the iOS app has no
    // sticker picker yet
    func sendSticker(_ model: StickerModel) {
        guard let sticker = model.sticker else { return }
        Task.detached {
            do {
                _ = try await TDLibManager.shared.client?.sendMessage(
                    chatId: self.chat?.id,
                    inputMessageContent: .from(sticker: sticker),
                    options: nil,
                    replyMarkup: nil,
                    replyTo: nil,
                    topicId: nil
                )


            } catch {
                self.logger.log(error, level: .error)
            }
        }
    }
    #endif
    
    func sendPhoto(fileURL: URL, caption: String = "", once: Bool = false) async throws {
        guard let chat, let client = TDLibManager.shared.client else { throw VoiceNoteError.unavailable }
        if once, await chat.regularPeer() == nil { throw VoiceNoteError.unavailable }
        let photo: InputMessagePhoto = .init(
            addedStickerFileIds: [],
            caption: caption.isEmpty ? nil : FormattedText(entities: [], text: caption),
            hasSpoiler: false,
            height: 0,
            photo: .inputFileLocal(.init(path: fileURL.path)),
            selfDestructType: once ? .messageSelfDestructTypeImmediately : nil,
            showCaptionAboveMedia: false,
            thumbnail: nil,
            width: 0
        )
        let message = try await client.sendMessage(
            chatId: chat.id, inputMessageContent: .inputMessagePhoto(photo),
            options: nil, replyMarkup: nil, replyTo: nil, topicId: nil
        )
        if case .messageSendingStateFailed(let failure) = message.sendingState {
            throw VoiceNoteError.rejected(failure.error.message)
        }
        await TelegramUploadFiles.shared.register(fileURL, message: message)
    }

    func sendLocation(latitude: Double, longitude: Double) {
        let location = InputMessageLocation(
            heading: 0,
            livePeriod: 0,
            location: Location(
                horizontalAccuracy: 0,
                latitude: latitude,
                longitude: longitude
            ),
            proximityAlertRadius: 0
        )
        let messageContent: InputMessageContent = .inputMessageLocation(location)

        Task.detached {
            do {
                _ = try await TDLibManager.shared.client?.sendMessage(
                    chatId: self.chat?.id,
                    inputMessageContent: messageContent,
                    options: nil,
                    replyMarkup: nil,
                    replyTo: nil,
                    topicId: nil
                )
            } catch {
                self.logger.log(error, level: .error)
            }
        }
    }

    func sendReaction(_ emoji: String, chatId: Int64, messageId: Int64) {
        
        Task.detached {
            do {
                
                let emoji = ReactionTypeEmoji(emoji: emoji)
                let reaction: ReactionType = .reactionTypeEmoji(emoji)
                
                _ = try await TDLibManager.shared.client?.addMessageReaction(
                    chatId: chatId,
                    isBig: false,
                    messageId: messageId,
                    reactionType: reaction,
                    updateRecentReactions: false
                )
                
                
            } catch {
                self.logger.log(error, level: .error)
            }
        }
    }

    static func sendToContact(name: String, text: String) async throws {
        guard let users = try await TDLibManager.shared.client?.searchContacts(
            limit: 1,
            query: name
        ), let userId = users.userIds.first else {
            throw MercurySendError.contactNotFound
        }

        guard let chat = try await TDLibManager.shared.client?.createPrivateChat(
            force: false,
            userId: userId
        ) else {
            throw MercurySendError.chatCreationFailed
        }

        let formattedText = FormattedText(entities: [], text: text)
        let message = InputMessageText(clearDraft: true, linkPreviewOptions: nil, text: formattedText)
        let _ = try await TDLibManager.shared.client?.sendMessage(
            chatId: chat.id,
            inputMessageContent: .inputMessageText(message),
            options: nil,
            replyMarkup: nil,
            replyTo: nil,
            topicId: nil
        )
    }

    // Swift.Error explicitly: TDLibKit declares its own `Error` type,
    // which would otherwise be picked up as a raw type here
    enum MercurySendError: Swift.Error, LocalizedError {
        case contactNotFound
        case chatCreationFailed

        var errorDescription: String? {
            switch self {
            case .contactNotFound: return "Contact not found"
            case .chatCreationFailed: return "Could not open chat"
            }
        }
    }

    static func sendQuickReply(text: String, chatId: Int64) {
        let logger = LoggerService(SendMessageService.self)
        let formattedText = FormattedText(entities: [], text: text)
        let message = InputMessageText(clearDraft: true, linkPreviewOptions: nil, text: formattedText)
        let messageContent: InputMessageContent = .inputMessageText(message)

        Task.detached {
            do {
                _ = try await TDLibManager.shared.client?.sendMessage(
                    chatId: chatId,
                    inputMessageContent: messageContent,
                    options: nil,
                    replyMarkup: nil,
                    replyTo: nil,
                    topicId: nil
                )
            } catch {
                logger.log(error, level: .error)
            }
        }
    }
}

#if os(watchOS)
// Mock drives SwiftUI previews via watch-only presentation models
class SendMessageServiceMock: SendMessageService {
    let onSendMessage: (MessageModel.MessageContent) -> Void

    init(_ onSendMessage: @escaping (MessageModel.MessageContent) -> Void) {
        self.onSendMessage = onSendMessage
        super.init(chat: nil)
    }

    override func sendTextMessage(_ text: String) {
        self.onSendMessage(.text(AttributedString(text)))
    }

    override func sendVoiceNote(_ filePath: URL, _ duration: Int) async throws {
        self.onSendMessage(.voiceNote(model: VoiceNoteModel(getPlayer: {
            return PlayerServiceMock()
        })))
    }

    override func sendSticker(_ sticker: StickerModel) {
        self.onSendMessage(.stickerImage(model: .init(emoji: "😃", getImage: sticker.getImage)))
    }
    override func sendReaction(_ emoji: String, chatId: Int64, messageId: Int64) {}
}
#endif
