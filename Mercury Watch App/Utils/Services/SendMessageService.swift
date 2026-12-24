//
//  SendMessageViewModel.swift
//  Mercury Watch App
//
//  Created by Marco Tammaro on 28/05/24.
//

import Foundation
import AgentCore
import TDLibKit
import SwiftOGG
import UIKit
import SwiftUI
import ImageIO
import PhotosUI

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
    var deliveryFailed: Bool {
        if case .messageSendingStateFailed = sendingState { return true }
        return false
    }

    var mediaSpoiler: Bool {
        switch content {
        case .messagePhoto(let value): return value.hasSpoiler
        case .messageVideo(let value): return value.hasSpoiler
        case .messageAnimation(let value): return value.hasSpoiler
        default: return false
        }
    }

    var containsSpoiler: Bool {
        switch content {
        case .messageText(let value): return value.text.containsSpoiler
        case .messageVoiceNote(let value): return value.caption.containsSpoiler
        case .messagePhoto(let value): return value.hasSpoiler || value.caption.containsSpoiler
        case .messageVideo(let value): return value.hasSpoiler || value.caption.containsSpoiler
        case .messageAnimation(let value): return value.hasSpoiler || value.caption.containsSpoiler
        default: return false
        }
    }

    var hidesPreview: Bool { selfDestructType != nil || autoDeleteIn > 0 }

    // The ordinary gallery and player can cache and replay. Never feed them
    // single-use attachments or protected media that need a timed viewer.
    var protectAttachment: Bool {
        switch content {
        case .messageText: return false
        case .messagePhoto(let photo): return photo.isSecret || selfDestructType != nil
        case .messageVideo(let video): return video.isSecret || selfDestructType != nil
        case .messageAnimation(let animation): return animation.isSecret || selfDestructType != nil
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
    private weak var originalClient = TDLibManager.shared.client

    func deletionRights(chat: Int64, message: Int64) async throws -> TelegramDeletionRights {
        guard self.chat?.id == chat, let client = originalClient,
              client === TDLibManager.shared.client else { throw VoiceNoteError.unavailable }
        let permissions = try await client.getMessageProperties(chatId: chat, messageId: message)
        return TelegramDeletionRights(onlyMe: permissions.canBeDeletedOnlyForSelf,
                                      everyone: permissions.canBeDeletedForAllUsers)
    }

    func deleteConfirmed(chat: Int64, message: Int64, revoke: Bool) async throws {
        guard self.chat?.id == chat, let client = originalClient,
              client === TDLibManager.shared.client else { throw VoiceNoteError.unavailable }
        try await client.deleteMessages(chatId: chat, messageIds: [message], revoke: revoke)
    }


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

    /// Returns when TDLib accepts the outgoing message, possibly still pending delivery.
    func sendTextMessage(_ text: String, replyingTo messageId: Int64? = nil) async throws {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let chat, let client = TDLibManager.shared.client else {
            throw VoiceNoteError.unavailable
        }
        let input = InputMessageText(clearDraft: true, linkPreviewOptions: nil,
                                     text: FormattedText(entities: [], text: trimmed))
        let reply: InputMessageReplyTo? = messageId.map {
            .inputMessageReplyToMessage(.init(checklistTaskId: 0, messageId: $0, quote: nil))
        }
        let message = try await client.sendMessage(
            chatId: chat.id, inputMessageContent: .inputMessageText(input),
            options: nil, replyMarkup: nil, replyTo: reply, topicId: nil
        )
        if case .messageSendingStateFailed(let failure) = message.sendingState {
            throw VoiceNoteError.rejected(failure.error.message)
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
    
    func sendPhoto(_ upload: TelegramPhotoUpload, caption: String = "", once: Bool = false) async throws {
        guard let chat, chat.permissions.canSendPhotos, let client = originalClient, client === TDLibManager.shared.client else { throw VoiceNoteError.unavailable }
        if once, await chat.regularPeer() == nil { throw VoiceNoteError.unavailable }
        guard client === TDLibManager.shared.client else { throw VoiceNoteError.unavailable }
        let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
        var registered = false
        defer { if !registered { try? FileManager.default.removeItem(at: fileURL) } }
        try upload.jpeg.write(to: fileURL, options: [.atomic, .completeFileProtection])
        let photo: InputMessagePhoto = .init(
            addedStickerFileIds: [],
            caption: caption.isEmpty ? nil : FormattedText(entities: [], text: caption),
            hasSpoiler: false,
            height: upload.height,
            photo: .inputFileLocal(.init(path: fileURL.path)),
            selfDestructType: once ? .messageSelfDestructTypeImmediately : nil,
            showCaptionAboveMedia: false,
            thumbnail: nil,
            width: upload.width
        )
        let message = try await client.sendMessage(
            chatId: chat.id, inputMessageContent: .inputMessagePhoto(photo),
            options: nil, replyMarkup: nil, replyTo: nil, topicId: nil
        )
        if case .messageSendingStateFailed(let failure) = message.sendingState {
            throw VoiceNoteError.rejected(failure.error.message)
        }
        await TelegramUploadFiles.shared.register(fileURL, message: message)
        registered = true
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

    static func reactions(_ info: MessageInteractionInfo?) -> [TelegramReaction] {
        (info?.reactions?.reactions ?? []).compactMap { reaction in
            guard case .reactionTypeEmoji(let value) = reaction.type else { return nil }
            return TelegramReaction(emoji: value.emoji, count: reaction.totalCount, chosen: reaction.isChosen)
        }
    }

    func reactionOptions(chatId: Int64, messageId: Int64) async throws -> [TelegramReaction] {
        guard chat?.id == chatId, let client = TDLibManager.shared.client else { throw VoiceNoteError.unavailable }
        let message = try await client.getMessage(chatId: chatId, messageId: messageId)
        guard message.chatId == chatId, message.id == messageId, message.sendingState == nil else {
            throw VoiceNoteError.unavailable
        }
        let available = try await client.getMessageAvailableReactions(chatId: chatId, messageId: messageId, rowSize: 4)
        guard client === TDLibManager.shared.client else { throw VoiceNoteError.unavailable }
        let allowed = (available.topReactions + available.recentReactions + available.popularReactions)
            .compactMap { reaction -> String? in
                guard !reaction.needsPremium, case .reactionTypeEmoji(let value) = reaction.type else { return nil }
                return value.emoji
            }
        return TelegramReaction.options(current: Self.reactions(message.interactionInfo), allowed: allowed)
    }

    func changeReaction(chatId: Int64, messageId: Int64, emoji: String, remove: Bool) async throws {
        guard chat?.id == chatId, let client = TDLibManager.shared.client else { throw VoiceNoteError.unavailable }
        let type = ReactionType.reactionTypeEmoji(.init(emoji: emoji))
        if remove {
            _ = try await client.removeMessageReaction(chatId: chatId, messageId: messageId, reactionType: type)
        } else {
            _ = try await client.addMessageReaction(chatId: chatId, isBig: false, messageId: messageId,
                                                    reactionType: type, updateRecentReactions: false)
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

    override func sendTextMessage(_ text: String, replyingTo messageId: Int64? = nil) async throws {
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
    override func changeReaction(chatId: Int64, messageId: Int64, emoji: String, remove: Bool) async throws {}
}
#endif

struct TelegramDeleteSheet: View {
    @State private var flow: TelegramDeletion
    let service: SendMessageService
    let close: () -> Void
    let accepted: () -> Void

    init(service: SendMessageService, chat: Int64, message: Int64,
         close: @escaping () -> Void, accepted: @escaping () -> Void) {
        self.service = service
        _flow = State(initialValue: TelegramDeletion(chat: chat, message: message))
        self.close = close
        self.accepted = accepted
    }

    var body: some View {
        List {
            Text("Delete this message?").font(.headline)
            if flow.busy { ProgressView() }
            if let error = flow.error {
                Text(error)
                Button("Retry permissions") { Task { await flow.load(service.deletionRights) } }
            }
            if let rights = flow.rights {
                if rights.onlyMe {
                    Button("Delete for Me", role: .destructive) { confirm(false) }
                }
                if rights.everyone {
                    Button("Delete for Everyone", role: .destructive) { confirm(true) }
                }
                if !rights.onlyMe && !rights.everyone { Text("Telegram doesn’t allow deleting this message.") }
            }
            Button("Cancel", role: .cancel, action: close)
        }
        .disabled(flow.busy)
        .interactiveDismissDisabled(flow.busy)
        .task { await flow.load(service.deletionRights) }
    }

    private func confirm(_ revoke: Bool) {
        Task {
            if await flow.confirm(revoke: revoke, fetch: service.deletionRights, send: service.deleteConfirmed) {
                accepted()
            }
        }
    }
}

/// Render only the first frame into a fresh JPEG so EXIF, GPS and other
/// source metadata never travel with a Telegram upload.
struct TelegramPhotoUpload: Sendable {
    let jpeg: Data
    let width: Int
    let height: Int

    static func prepare(_ data: Data) throws -> Self {
        guard let source = CGImageSourceCreateWithData(data as CFData,
            [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1600
              ] as CFDictionary) else { throw CocoaError(.fileReadCorruptFile) }
        let bytes = NSMutableData()
        guard let output = CGImageDestinationCreateWithData(bytes, "public.jpeg" as CFString, 1, nil)
        else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(output, image, [
            kCGImageDestinationLossyCompressionQuality: 0.88
        ] as CFDictionary)
        guard CGImageDestinationFinalize(output) else { throw CocoaError(.fileWriteUnknown) }
        return Self(jpeg: bytes as Data, width: image.width, height: image.height)
    }
}

struct TelegramPhotoChoices {
    let requiresOnce: Bool
    let eligible: Bool
    var regular: Bool { !requiresOnce }
    var once: Bool { eligible }

    func allows(once requested: Bool) -> Bool { requested ? once : regular }
}

struct TelegramPhotoReview: View {
    let item: PhotosPickerItem
    let service: SendMessageService
    let title: String
    let initialCaption: String
    let requiresOnce: Bool
    let accepted: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var upload: TelegramPhotoUpload?
    @State private var caption = ""
    @State private var allowOnce = false
    @State private var sending = false
    @State private var error: String?
    @State private var attempt = 0
    private var choices: TelegramPhotoChoices {
        TelegramPhotoChoices(requiresOnce: requiresOnce, eligible: allowOnce)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                Text("Send photo to \(title)?").font(.headline)
                if let upload, let image = UIImage(data: upload.jpeg) {
                    Image(uiImage: image).resizable().scaledToFit()
                        .accessibilityLabel("Selected photo")
                    TextField("Caption", text: $caption)
                    if choices.regular {
                        Button("Send") { send(upload, once: false) }
                            .buttonStyle(.borderedProminent)
                    }
                    if choices.once {
                        Button("Send once") { send(upload, once: true) }
                    }
                } else if error != nil {
                    Button("Retry") { attempt += 1 }
                } else {
                    ProgressView("Preparing photo")
                }
                if let error { Text(error).foregroundStyle(.red) }
                if sending { ProgressView("Sending") }
                Button("Cancel", role: .cancel) { dismiss() }
            }
            .padding()
            .disabled(sending)
        }
        .interactiveDismissDisabled(sending)
        .task(id: attempt) {
            error = nil
            caption = initialCaption
            do {
                guard let bytes = try await item.loadTransferable(type: Data.self) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                let prepared = try await Task.detached(priority: .userInitiated) {
                    try TelegramPhotoUpload.prepare(bytes)
                }.value
                try Task.checkCancellation()
                upload = prepared
                allowOnce = await service.chat?.regularPeer() != nil
                if requiresOnce && !allowOnce { error = "View once unavailable. Cancel and try again." }
            } catch {
                self.error = "Couldn’t prepare the selected photo."
            }
        }
    }

    private func send(_ photo: TelegramPhotoUpload, once: Bool) {
        guard !sending, choices.allows(once: once) else { return }
        sending = true
        error = nil
        let submitted = caption
        Task {
            defer { sending = false }
            do {
                try await service.sendPhoto(photo, caption: submitted, once: once)
                accepted(initialCaption)
                dismiss()
            } catch {
                self.error = "Couldn’t confirm delivery. Check the chat before retrying."
            }
        }
    }
}
