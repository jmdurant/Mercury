//
//  MessageOptionsViewModel.swift
//  Mercury Watch App
//
//  Created by Alessandro Alberti on 11/09/24.
//

import SwiftUI
import TDLibKit
import AgentCore

@Observable
class MessageOptionsViewModel {
    
    var emojis: [String] = []
    var chosen = Set<String>()
    var reacting = false
    var reactionFailed = false
    var reactionLoadFailed = false
    var showReportMessageOptions: Bool = false
    var showDeleteConfirmation: Bool = false
    var showMessageInfo: Bool = false
    private var sharePermitted = false
    private var shareableContent = false
    var canShare: Bool {
        guard let type = model.chatType else { return false }
        if case .chatTypeSecret = type { return false }
        return sharePermitted && shareableContent
    }
    var onReply: (() -> Void)?
    var messageInfo: MessageInfoData?
    var shareText: String?
    var shareImage: UIImage?
    var shareFileURL: URL?
    var showShareSheet: Bool = false
    
    var shouldDisplayReportButton: Bool {
        if case .chatTypeBasicGroup(_) = model.chatType { return true }
        if case .chatTypeSupergroup(_) = model.chatType { return true }
        return false
    }
    
    let model: MessageOptionsModel
    let reportMessageOptions: [ReportReason] = [.reportReasonSpam, .reportReasonViolence, .reportReasonPornography, .reportReasonChildAbuse, .reportReasonCopyright, .reportReasonUnrelatedLocation, .reportReasonFake, .reportReasonIllegalDrugs, .reportReasonPersonalDetails]
    
    private let logger = LoggerService(MessageOptionsViewModel.self)
    
    init(model: MessageOptionsModel, onReply: (() -> Void)? = nil) {
        self.model = model
        self.onReply = onReply
        Task.detached(priority: .high) {
            await self.getReactions()
            await self.loadSharePermission()
            await self.checkShareProperties()
        }
    }
    
    @MainActor func getReactions() async {
        reactionLoadFailed = false
        do {
            let choices = try await model.sendService.reactionOptions(chatId: model.chatId, messageId: model.messageId)
            chosen = Set(choices.filter(\.chosen).map(\.emoji))
            emojis = choices.map(\.emoji)
        } catch {
            reactionLoadFailed = true
        }
    }

    fileprivate func loadSharePermission() async {
        
        let chatId = model.chatId
        let messageId = model.messageId
        
        do {
            
            guard let message = try await TDLibManager.shared.client?.getMessage(
                chatId: chatId,
                messageId: messageId
            ) else { return }
            
            await MainActor.run {
                self.shareableContent = message.canBeSaved && !message.hidesPreview && !message.protectAttachment && !message.mediaSpoiler
            }
        } catch {
            self.logger.log(error, level: .error)
        }
    }
    
    @MainActor func sendReaction(_ emoji: String) async -> Bool {
        guard !reacting, emojis.contains(emoji) else { return false }
        reacting = true
        defer { reacting = false }
        do {
            try await model.sendService.changeReaction(chatId: model.chatId, messageId: model.messageId,
                                                       emoji: emoji, remove: chosen.contains(emoji))
            WKInterfaceDevice.current().play(.click)
            return true
        } catch {
            reactionFailed = true
            HapticService.actionFailed()
            return false
        }
    }

    fileprivate func checkShareProperties() async {
        do {
            guard let properties = try await TDLibManager.shared.client?.getMessageProperties(
                chatId: model.chatId,
                messageId: model.messageId
            ) else { return }

            await MainActor.run {
                self.sharePermitted = properties.canBeSaved
            }
        } catch {
            logger.log(error, level: .error)
        }
    }

    func replyToMessage() {
        onReply?()
    }

    func loadShareContent() {
        guard canShare else { return }
        Task {
            do {
                guard let message = try await TDLibManager.shared.client?.getMessage(
                    chatId: model.chatId,
                    messageId: model.messageId
                ), message.canBeSaved, !message.hidesPreview, !message.protectAttachment, !message.mediaSpoiler else { return }

                await MainActor.run {
                    switch message.content {
                    case .messageText(let msg):
                        self.shareText = msg.text.visibleText
                        self.showShareSheet = true

                    case .messagePhoto(let msg):
                        self.shareText = msg.caption.text.isEmpty ? nil : msg.caption.visibleText
                        Task {
                            if let photo = msg.photo.lowRes,
                               let image = await FileService.getImage(for: photo) {
                                await MainActor.run {
                                    self.shareImage = image
                                    self.showShareSheet = true
                                }
                            }
                        }

                    case .messageVideo(let msg):
                        self.shareText = msg.caption.text.isEmpty ? nil : msg.caption.visibleText
                        Task {
                            if let url = await FileService.getFilePath(for: msg.video.video) {
                                await MainActor.run {
                                    self.shareFileURL = url
                                    self.showShareSheet = true
                                }
                            }
                        }

                    case .messageAnimation(let msg):
                        Task {
                            if let url = await FileService.getFilePath(for: msg.animation.animation) {
                                await MainActor.run {
                                    self.shareFileURL = url
                                    self.showShareSheet = true
                                }
                            }
                        }

                    case .messageVoiceNote(let msg):
                        Task {
                            if let url = await FileService.getFilePath(for: msg.voiceNote.voice) {
                                await MainActor.run {
                                    self.shareFileURL = url
                                    self.showShareSheet = true
                                }
                            }
                        }

                    case .messageLocation(let msg):
                        self.shareText = "https://maps.apple.com/?ll=\(msg.location.latitude),\(msg.location.longitude)"
                        self.showShareSheet = true

                    default:
                        self.shareText = String(message.description.characters)
                        self.showShareSheet = true
                    }
                }
            } catch {
                logger.log(error, level: .error)
            }
        }
    }

    func loadMessageInfo() {
        Task {
            do {
                guard let message = try await TDLibManager.shared.client?.getMessage(
                    chatId: model.chatId,
                    messageId: model.messageId
                ) else { return }

                let senderName = await message.senderId.username() ?? "Unknown"
                let date = Date(timeIntervalSince1970: TimeInterval(message.date))

                var forwardedFrom: String? = nil
                if let forwardInfo = message.forwardInfo {
                    let forwardDate = Date(timeIntervalSince1970: TimeInterval(forwardInfo.date))
                    switch forwardInfo.origin {
                    case .messageOriginUser(let user):
                        let u = try? await TDLibManager.shared.client?.getUser(userId: user.senderUserId)
                        forwardedFrom = "\(u?.fullName ?? "User") on \(forwardDate.formatted(.dateTime.month().day().hour().minute()))"
                    case .messageOriginChat(let chat):
                        forwardedFrom = chat.senderChatId != 0 ? "Chat" : "Unknown"
                    case .messageOriginChannel(let channel):
                        let c = try? await TDLibManager.shared.client?.getChat(chatId: channel.chatId)
                        forwardedFrom = c?.title ?? "Channel"
                    case .messageOriginHiddenUser(let hidden):
                        forwardedFrom = hidden.senderName
                    }
                }

                let viewCount = message.interactionInfo?.viewCount ?? 0
                let forwardCount = message.interactionInfo?.forwardCount ?? 0

                let info = MessageInfoData(
                    senderName: senderName,
                    date: date,
                    messageId: message.id,
                    forwardedFrom: forwardedFrom,
                    viewCount: viewCount > 0 ? viewCount : nil,
                    forwardCount: forwardCount > 0 ? forwardCount : nil,
                    isOutgoing: message.isOutgoing
                )

                await MainActor.run {
                    self.messageInfo = info
                    self.showMessageInfo = true
                }
            } catch {
                logger.log(error, level: .error)
            }
        }
    }

    func reportMessage(_ reason: ReportReason) {
        let chatId = model.chatId
        let messageId = model.messageId
        
        Task {
            do {
                // New TDLib report flow: the initial request (empty optionId)
                // returns the server's report options; pick the one matching
                // the selected reason, falling back to the first
                let result = try await TDLibManager.shared.client?.reportChat(
                    chatId: chatId,
                    messageIds: [messageId],
                    optionId: Data(),
                    text: nil
                )

                if case .reportChatResultOptionRequired(let required) = result {
                    let option = required.options.first {
                        $0.text.localizedCaseInsensitiveContains(reason.description)
                    } ?? required.options.first

                    if let option {
                        _ = try await TDLibManager.shared.client?.reportChat(
                            chatId: chatId,
                            messageIds: [messageId],
                            optionId: option.id,
                            text: nil
                        )
                    }
                }
            } catch {
                logger.log(error)
            }
            
            await MainActor.run {
                self.showReportMessageOptions = false
            }
        }
    }
}

struct MessageInfoData {
    let senderName: String
    // Foundation.Date explicitly: TDLibKit also declares a `Date` type
    let date: Foundation.Date
    let messageId: Int64
    let forwardedFrom: String?
    let viewCount: Int?
    let forwardCount: Int?
    let isOutgoing: Bool
}

class MessageOptionsViewModelMock: MessageOptionsViewModel {
    init() {
        super.init(
            model: MessageOptionsModel(
                chatId: 0,
                messageId: 0,
                sendService: SendMessageServiceMock { _ in }
            ),
            onReply: nil
        )
    }
    
    override var shouldDisplayReportButton: Bool {
        return true
    }
    
    override func getReactions() async {
        self.emojis = ["🤣", "❤️", "🤝", "🔥",
                       "👌", "😱", "👀", "‍‍❤️‍🔥",
                       "🤯", "😢", "😭", "🗿"]
    }
    
    override func loadSharePermission() async {}
    override func reportMessage(_ reason: ReportReason) {
        self.showReportMessageOptions = false
    }
}
