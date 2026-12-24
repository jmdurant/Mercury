//
//  ChatDetailScreen.swift
//  ClawWatch iOS
//
//  iOS chat detail on the shared TDLib services: Markdown & code-block
//  rendering for agent replies, inline photos, inline voice note playback,
//  inline keyboards, timestamps, photo send (PHPicker), and walkie-talkie.
//

import SwiftUI
import AgentCore
import PhotosUI
import AVFoundation
import TDLibKit
import UIKit

struct MessageRow: Identifiable {
    let id: Int64
    let text: String
    let attributedText: AttributedString?
    let date: Foundation.Date
    let isOutgoing: Bool
    let photo: Photo?
    let voiceFile: File?
    let voiceDuration: Int
    let buttonRows: [[InlineKeyboardButton]]
    var reactions: [TelegramReaction] = []
    var replyToID: Int64?
    var canReply = false
    var deliveryFailed = false
    var protectedMedia = false
    var canCopy = false
    var mediaSpoiler = false
    var codeBlocks: [MessageSegment.Preformatted] = []
}

@Observable
final class ChatDetailStore: TDLibManagerProtocol {

    let chatId: Int64
    var messages: [MessageRow] = []
    @ObservationIgnored weak var activeSearch: TelegramSearch?
    private(set) var deleted = Set<Int64>()
    private var historyCursor: Int64 = 0
    var loadingHistory = false
    var historyEnded = false
    var historyFailed = false
    var sendService: SendMessageService?
    var autoDelete = 0
    var privacyBusy = false
    var privacyError: String?
    var regularPeer: Int64?
    var secretStatus: String?
    var secret: Bool { sendService?.chat?.isSecretConversation == true }
    var allowAutomation: Bool { sendService != nil && !secret }

    @MainActor func setTimer(_ seconds: Int) {
        guard !privacyBusy, let sendService else { return }
        privacyBusy = true
        Task {
            defer { privacyBusy = false }
            do {
                try await sendService.setAutoDeleteTime(seconds)
                autoDelete = seconds
            } catch { privacyError = "Telegram did not change the timer. Check your chat permissions." }
        }
    }

    @MainActor func startSecret() {
        guard !privacyBusy, let regularPeer, let client = TDLibManager.shared.client else { return }
        privacyBusy = true
        Task {
            defer { privacyBusy = false }
            guard let chat = try? await client.createNewSecretChat(userId: regularPeer),
                  chat.isSecretConversation else {
                privacyError = "Telegram could not start a Secret Chat with this contact."
                return
            }
            AppState.shared.pendingNotificationChatId = chat.id
        }
    }

    @MainActor func updateSecret(_ value: SecretChat) {
        guard case .chatTypeSecret(let peer) = sendService?.chat?.type,
              peer.secretChatId == value.id else { return }
        switch value.state {
        case .secretChatStatePending: secretStatus = "Waiting for key exchange…"
        case .secretChatStateReady: secretStatus = nil
        case .secretChatStateClosed: secretStatus = "Secret Chat closed"
        }
    }

    // Push-to-talk (walkie-talkie)
    var isRecording = false
    private var recorder: RecorderService?
    private var recURL: URL?

    // Inline voice note playback
    var playingMessageId: Int64?
    var loadingVoiceMessageId: Int64?
    private var activePlayer: PlayerService?

    // Agent live voice — only offered in assistant chats
    let isAssistantChat: Bool

    init(chatId: Int64) {
        self.chatId = chatId
        self.isAssistantChat = AutoResponderStore.isAssistantChat(chatId)
        TDLibManager.shared.subscribe(self)
    }
    deinit {
        activePlayer?.stopPlayingAudio()
        TDLibManager.shared.unsubscribe(self)
    }

    func updateHandler(update: Update) {
        switch update {
        case .updateChatMessageAutoDeleteTime(let timer) where timer.chatId == chatId:
            Task { @MainActor in autoDelete = timer.messageAutoDeleteTime }
        case .updateSecretChat(let event):
            Task { @MainActor in updateSecret(event.secretChat) }
        case .updateNewMessage(let m) where m.message.chatId == chatId:
            Task { @MainActor in upsert(m.message) }
        case .updateMessageInteractionInfo(let u) where u.chatId == chatId:
            Task { @MainActor in
                if let index = messages.firstIndex(where: { $0.id == u.messageId }) {
                    messages[index].reactions = SendMessageService.reactions(u.interactionInfo)
                }
            }
        case .updateMessageContent(let u) where u.chatId == chatId:
            // Streaming agent replies (and edits) change content in place.
            Task { @MainActor in updateContent(messageId: u.messageId, content: u.newContent) }
        case .updateMessageSendFailed(let u) where u.message.chatId == chatId:
            Task { @MainActor in replaceSentMessage(oldId: u.oldMessageId, with: u.message) }
        case .updateMessageSendSucceeded(let u) where u.message.chatId == chatId:
            Task { @MainActor in replaceSentMessage(oldId: u.oldMessageId, with: u.message) }
        case .updateDeleteMessages(let u) where u.chatId == chatId && (u.isPermanent || !u.fromCache):
            let deleted = Set(u.messageIds)
            Task { @MainActor in
                self.deleted.formUnion(deleted)
                for row in messages where deleted.contains(row.id) {
                    if playingMessageId == row.id || loadingVoiceMessageId == row.id { stopVoicePlayback() }
                }
                messages.removeAll { deleted.contains($0.id) }
            }
        default:
            break
        }
    }
    func connectionStateUpdate(state: ConnectionState) {}
    func authorizationStateUpdate(state: AuthorizationState) {}

    @MainActor private func upsert(_ m: Message) {
        guard !deleted.contains(m.id) else { return }
        let built = row(from: m)
        if let idx = messages.firstIndex(where: { $0.id == m.id }) {
            messages[idx] = built
        } else {
            messages.append(built)
        }
    }

    @MainActor private func replaceSentMessage(oldId: Int64, with message: Message) {
        TelegramDelivery.apply(row(from: message), replacing: oldId, rows: &messages, retired: &deleted)
    }

    @MainActor private func updateContent(messageId: Int64, content: MessageContent) {
        activeSearch?.invalidate(messageId)
        guard let idx = messages.firstIndex(where: { $0.id == messageId }) else { return }
        let old = messages[idx]
        guard !old.protectedMedia else { return }
        let parsed = Self.extractContent(content)
        messages[idx] = MessageRow(
            id: old.id,
            text: parsed.text,
            attributedText: parsed.attributedText,
            date: old.date,
            isOutgoing: old.isOutgoing,
            photo: parsed.photo,
            voiceFile: parsed.voiceFile,
            voiceDuration: parsed.voiceDuration,
            buttonRows: old.buttonRows, reactions: old.reactions, replyToID: old.replyToID, canReply: old.canReply, deliveryFailed: old.deliveryFailed, canCopy: old.canCopy, mediaSpoiler: content.photoSpoiler, codeBlocks: content.codeBlocks)   // reply markup isn't in a content edit
    }

    private static func extractContent(_ content: MessageContent) -> (
        text: String,
        attributedText: AttributedString?,
        photo: Photo?,
        voiceFile: File?,
        voiceDuration: Int
    ) {
        switch content {
        case .messageText(let msg):
            let attr = msg.text.entities.isEmpty ? nil : msg.text.attributedString
            return (msg.text.visibleText, attr, nil, nil, 0)
        case .messagePhoto(let msg):
            guard !msg.isSecret else { return ("Disappearing media", nil, nil, nil, 0) }
            let caption = msg.caption.visibleText
            let attr = msg.caption.entities.isEmpty ? nil : msg.caption.attributedString
            return (caption, attr, msg.photo, nil, 0)
        case .messageVoiceNote(let msg):
            let caption = msg.caption.visibleText
            let attr = msg.caption.entities.isEmpty ? nil : msg.caption.attributedString
            return (caption, attr, nil, msg.voiceNote.voice, msg.voiceNote.duration)
        default:
            return (String(content.description.characters), nil, nil, nil, 0)
        }
    }

    private func row(from m: Message) -> MessageRow {
        if m.protectAttachment {
            return MessageRow(id: m.id, text: "Disappearing media", attributedText: nil,
                              date: Foundation.Date(timeIntervalSince1970: TimeInterval(m.date)),
                              isOutgoing: m.isOutgoing, photo: nil, voiceFile: nil, voiceDuration: 0,
                              buttonRows: [], deliveryFailed: m.deliveryFailed, protectedMedia: true)
        }
        var replyToID: Int64?
        if case .messageReplyToMessage(let reference) = m.replyTo {
            replyToID = reference.chatId == m.chatId ? reference.messageId : 0
        }
        let parsed = Self.extractContent(m.content)
        return MessageRow(
            id: m.id,
            text: parsed.text,
            attributedText: parsed.attributedText,
            date: Foundation.Date(timeIntervalSince1970: TimeInterval(m.date)),
            isOutgoing: m.isOutgoing,
            photo: parsed.photo,
            voiceFile: parsed.voiceFile,
            voiceDuration: parsed.voiceDuration,
            buttonRows: InlineButtonService.buttons(for: m), reactions: SendMessageService.reactions(m.interactionInfo), replyToID: replyToID, canReply: m.sendingState == nil && m.id != 0, deliveryFailed: m.deliveryFailed, canCopy: m.canBeSaved && !m.hidesPreview, mediaSpoiler: m.mediaSpoiler, codeBlocks: m.content.codeBlocks)
    }

    @MainActor func toggleVoicePlayback(for row: MessageRow) {
        guard let voiceFile = row.voiceFile else { return }
        if playingMessageId == row.id, let player = activePlayer {
            if player.isPlaying {
                player.pausePlayingAudio()
                playingMessageId = nil
            } else {
                player.startPlayingAudio()
                playingMessageId = row.id
            }
            return
        }

        stopVoicePlayback()
        loadingVoiceMessageId = row.id
        Task {
            guard let path = await FileService.getFilePath(for: voiceFile) else {
                await MainActor.run { self.loadingVoiceMessageId = nil }
                return
            }
            await MainActor.run {
                guard self.loadingVoiceMessageId == row.id else { return }
                self.loadingVoiceMessageId = nil
                do {
                    let player = try PlayerService(audioFilePath: path)
                    self.activePlayer = player
                    self.playingMessageId = row.id
                    player.startPlayingAudio()
                } catch {
                    LoggerService(ChatDetailStore.self).log(error, level: .error)
                    self.playingMessageId = nil
                }
            }
        }
    }

    @MainActor func stopVoicePlayback() {
        activePlayer?.stopPlayingAudio()
        activePlayer = nil
        playingMessageId = nil
        loadingVoiceMessageId = nil
    }

    func isPlayingVoice(_ messageId: Int64) -> Bool {
        playingMessageId == messageId && (activePlayer?.isPlaying == true)
    }

    @MainActor func tap(_ button: InlineKeyboardButton, messageId: Int64) async {
        if let toast = await InlineButtonService.tap(button, chatId: chatId, messageId: messageId),
           !toast.isEmpty {
            // Surface the bot's callback answer as a transient system row
            messages.append(MessageRow(id: Int64.random(in: Int64.min ... -1),
                                       text: toast, attributedText: nil, date: Foundation.Date(),
                                       isOutgoing: false, photo: nil, voiceFile: nil,
                                       voiceDuration: 0, buttonRows: []))
        }
    }

    /// Press-and-hold to talk: start recording a voice note.
    @MainActor func startTalking() async {
        guard !isRecording, await AVAudioApplication.requestRecordPermission(),
              !Task.isCancelled, !LiveVoiceService.shared.callActive else { return }
        stopVoicePlayback()
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".m4a")
        let rec = RecorderService(recFilePath: url)
        rec.initAudioRecorder()
        guard rec.startRecordingAudio() else { HapticService.actionFailed(); return }
        recorder = rec; recURL = url; isRecording = true
        HapticService.pttTalkStarted()
    }

    @MainActor func cancelRecording() {
        guard isRecording else { return }
        recorder?.stopRecordingAudio()
        if let recURL { try? FileManager.default.removeItem(at: recURL) }
        isRecording = false
        recorder = nil
        recURL = nil
    }

    /// Release to send. Sub-half-second holds are discarded as accidental taps.
    @MainActor func stopTalkingAndSend(once: Bool) {
        guard isRecording, let rec = recorder, let url = recURL else { return }
        rec.stopRecordingAudio()
        let duration = rec.elapsedTime
        isRecording = false; recorder = nil; recURL = nil
        guard duration >= 0.5 else {
            try? FileManager.default.removeItem(at: url)
            HapticService.actionFailed()
            return
        }
        Task {
            guard let sendService else { HapticService.actionFailed(); return }
            do {
                try await sendService.sendVoiceNote(url, Int(duration), once: once)
                HapticService.messageSent()
            } catch {
                privacyError = "Telegram could not send this voice note."
                HapticService.actionFailed()
            }
        }
    }

    @MainActor func load() async {
        do {
            if let chat = try await TDLibManager.shared.client?.getChat(chatId: chatId) {
                if sendService == nil { sendService = SendMessageService(chat: chat) }
                autoDelete = chat.messageAutoDeleteTime
                if case .chatTypeSecret(let info) = chat.type {
                    secretStatus = "Waiting for key exchange…"
                    if let state = try? await TDLibManager.shared.client?.getSecretChat(secretChatId: info.secretChatId) {
                        updateSecret(state)
                    }
                } else { regularPeer = await chat.regularPeer() }
            }
            if historyCursor == 0 { await loadOlder() }
        } catch {
            historyFailed = true
            LoggerService(ChatDetailStore.self).log(error, level: .error)
        }
    }

    @MainActor func loadOlder() async {
        guard !loadingHistory, !historyEnded else { return }
        loadingHistory = true
        defer { loadingHistory = false }
        let page = await TelegramHistory.messages(chat: chatId, before: historyCursor, limit: 40)
        guard !Task.isCancelled else { return }
        historyFailed = page.failed
        historyEnded = page.exhausted
        historyCursor = page.cursor
        messages = TelegramDelivery.merge(history: page.rows.map { row(from: $0) }, live: messages, retired: deleted)
    }

    // MARK: - Read state (clears the unread badge)

    func openChat() {
        Task.detached { try? await TDLibManager.shared.client?.openChat(chatId: self.chatId) }
    }
    func closeChat() {
        Task.detached { try? await TDLibManager.shared.client?.closeChat(chatId: self.chatId) }
    }
    /// Mark the newest message seen — TDLib advances the read pointer over all
    /// older messages too, so this clears the whole unread count.
    func markNewestRead() {
        guard let last = messages.last?.id, last > 0 else { return }
        Task.detached {
            try? await TDLibManager.shared.client?.viewMessages(
                chatId: self.chatId, forceRead: true, messageIds: [last], source: nil)
        }
    }
}

struct ChatDetailScreen: View {

    let title: String
    let canMatchByTitle: Bool
    let canLink: Bool
    @State private var showInboxLink = false
    @State private var showSearch = false
    @State private var deletionTarget: MessageRow?
    @State private var reactionTarget: MessageRow?
    @Bindable private var autoplay = PTTStore.shared

    private var groupedAgent: OpenClawNodeService.OCAgent? {
        canLink && store.allowAutomation ? node.inboxAgent(for: store.chatId) : nil
    }
    @State private var store: ChatDetailStore
    @State private var draft = ""
    @State private var sendingText = false
    @State private var replyID: Int64?
    @State private var pickedItem: PhotosPickerItem?
    @State private var reviewingPhoto = false
    @State private var sendOnce = false
    @State private var confirmSecret = false
    @State private var noteStart: Task<Void, Never>?
    @GestureState private var holdingNote = false
    @State private var showLiveVoice = false
    @State private var node = OpenClawNodeService.shared
    @State private var didInitialScroll = false
    @State private var isNearBottom = true

    /// A chat is a live-voice target if it's explicitly an assistant chat, or
    /// its title matches an agent from the gateway roster (auto-routing).
    private var isVoiceChat: Bool {
        store.allowAutomation && (groupedAgent != nil || store.isAssistantChat || (canMatchByTitle && node.agent(forChatTitle: title) != nil))
    }

    private var linkedAgent: OpenClawNodeService.OCAgent? {
        guard isVoiceChat else { return nil }
        if let groupedAgent { return groupedAgent }
        let saved = LiveVoiceService.shared.agentId(forChat: store.chatId)
        if saved.isEmpty { return canMatchByTitle ? node.agent(forChatTitle: title) : nil }
        return node.agents.first { $0.id == saved } ?? .init(id: saved, name: saved)
    }

    private let quickReplies = ["👍", "On my way", "Thanks!", "Give me a minute", "Call you soon"]

    init(chatId: Int64, title: String, canMatchByTitle: Bool, canLink: Bool, initialDraft: String = "") {
        self.title = title
        self.canMatchByTitle = canMatchByTitle
        self.canLink = canLink
        _store = State(initialValue: ChatDetailStore(chatId: chatId))
        _draft = State(initialValue: initialDraft)
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 8) {
                        if store.loadingHistory {
                            ProgressView()
                        } else if !store.historyEnded {
                            Button(store.historyFailed ? "Retry history" : "Load older messages") {
                                let anchor = store.messages.first?.id
                                Task {
                                    if store.sendService == nil { await store.load() }
                                    else { await store.loadOlder() }
                                    if let anchor, store.messages.first?.id != anchor {
                                        proxy.scrollTo(anchor, anchor: .top)
                                    }
                                }
                            }
                        }
                        ForEach(store.messages) { row in
                            VStack(alignment: row.isOutgoing ? .trailing : .leading, spacing: 4) {
                                HStack {
                                    if row.isOutgoing { Spacer(minLength: 40) }
                                    messageBubble(for: row)
                                    if !row.isOutgoing { Spacer(minLength: 40) }
                                }
                                inlineButtons(for: row)
                            }
                            .id(row.id)
                        }
                    }
                    .padding()
                }
                .defaultScrollAnchor(.bottom)   // lay out anchored to newest (no top-first flash)
                .opacity(didInitialScroll ? 1 : 0)
                .onScrollGeometryChange(for: Bool.self) { geo in
                    geo.contentOffset.y + geo.containerSize.height >= geo.contentSize.height - 120
                } action: { _, near in isNearBottom = near }
                // Follow a streaming reply (newest message grows in place, no
                // count change) — but only if you're already at the bottom, so
                // scrolling up to read a long response isn't yanked back down.
                .onChange(of: store.messages.last?.text) { _, _ in
                    if didInitialScroll && isNearBottom { scrollToBottom(proxy, animated: true) }
                }
                .onChange(of: store.messages.last?.id) { _, _ in
                    // Always follow your own sent messages; otherwise only when near bottom.
                    if !didInitialScroll || isNearBottom || store.messages.last?.isOutgoing == true {
                        scrollToBottom(proxy, animated: didInitialScroll)
                    }
                    store.markNewestRead()   // clear unread as messages arrive
                    if !didInitialScroll {
                        // Reveal once positioned at the bottom, killing the jump.
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                            withAnimation(.easeIn(duration: 0.12)) { didInitialScroll = true }
                        }
                    }
                }
                .onAppear {
                    scrollToBottom(proxy, animated: false)
                    // Fallback reveal (e.g. empty chat where count never changes).
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        if !didInitialScroll { withAnimation(.easeIn(duration: 0.12)) { didInitialScroll = true } }
                    }
                }
            }
            if let agent = groupedAgent, !store.isRecording {
                NavigationLink("OpenClaw chat · " + agent.name) {
                    GatewayConversation(agentID: agent.id, name: agent.name)
                }.disabled(LiveVoiceService.shared.callActive)
            }
            if let status = store.secretStatus {
                Text(status).font(.caption).padding()
            } else {
                if sendOnce {
                    Button("Next photo or voice note sends once · Cancel") { sendOnce = false }
                        .font(.caption).disabled(store.isRecording || pickedItem != nil)
                }
                if let replyID {
                    let target = store.messages.first { $0.id == replyID && $0.canReply }
                    HStack {
                        Image(systemName: "arrowshape.turn.up.left.fill")
                        if let target {
                            Text(verbatim: target.text.isEmpty || target.mediaSpoiler || !canCopy(target) ? "Replying to message" : target.text)
                                .lineLimit(1)
                        } else {
                            Text("Message unavailable. Cancel reply to send separately.")
                        }
                        Spacer()
                        Button("Cancel reply") { self.replyID = nil }.disabled(sendingText)
                    }.font(.caption).padding(.horizontal)
                }
                composeBar.disabled(store.sendService == nil || pickedItem != nil || sendingText)
            }
        }
        .navigationTitle(store.secret ? "🔒 " + title : title)
        .confirmationDialog("Start a separate Secret Chat with " + title + "?", isPresented: $confirmSecret, titleVisibility: .visible) {
            Button("Start Secret Chat") { store.startSecret() }
        } message: {
            Text("This device keeps the encrypted chat. Your existing conversation stays as it is.")
        }
        .alert("Telegram", isPresented: Binding(get: { store.privacyError != nil }, set: { if !$0 { store.privacyError = nil } })) {
            Button("OK") {}
        } message: { Text(store.privacyError ?? "") }
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $deletionTarget) { row in
            if let service = store.sendService, !store.deleted.contains(row.id) {
                TelegramDeleteSheet(service: service, chat: store.chatId, message: row.id,
                                    close: { deletionTarget = nil }, accepted: { deletionTarget = nil })
                    .presentationDetents([.medium, .large])
            } else {
                Text("Message unavailable")
            }
        }
        .sheet(item: $reactionTarget) { row in
            if let service = store.sendService, !store.deleted.contains(row.id) {
                PhoneReactions(service: service, chat: store.chatId, message: row.id)
                    .presentationDetents([.medium, .large])
            } else {
                Text("Message unavailable")
            }
        }
        .sheet(isPresented: $showSearch) {
            NavigationStack {
                TelegramSearchList(search: .apple(chat: store.chatId, secret: store.secret), deleted: store.deleted) { store.activeSearch = $0 }
                    .toolbar { Button("Done") { showSearch = false } }
            }
        }
        .sheet(isPresented: $showInboxLink) {
            NavigationStack {
                InboxLinkOptions(chatID: store.chatId)
                    .toolbar { Button("Done") { showInboxLink = false } }
            }
        }
        .fullScreenCover(isPresented: $showLiveVoice) {
            LiveVoiceView(isPresented: $showLiveVoice, chatId: store.chatId,
                          agentLabel: linkedAgent?.name ?? title, suggestedAgentID: linkedAgent?.id, grouped: groupedAgent != nil)
        }
        .toolbar {
            if isVoiceChat {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showLiveVoice = true
                    } label: {
                        Image(systemName: "waveform")
                    }
                    .disabled(store.isRecording)
                    .accessibilityLabel("Talk to " + (linkedAgent?.name ?? title))
                }
            }
            if (store.allowAutomation && autoplay.shouldAutoPlay(in: store.chatId)) || store.autoDelete != 0 {
                ToolbarItem(placement: .principal) {
                    HStack(spacing: 5) {
                        Text(store.secret ? "🔒 " + title : title).font(.headline).lineLimit(1)
                        if store.allowAutomation && autoplay.shouldAutoPlay(in: store.chatId) {
                            Image(systemName: "speaker.wave.2.fill")
                                .font(.caption).foregroundStyle(.green)
                                .accessibilityLabel("Voice message autoplay on")
                        }
                        if store.autoDelete != 0 {
                            Image(systemName: "timer").font(.caption).foregroundStyle(.blue)
                                .accessibilityLabel("Disappearing messages on")
                        }
                    }
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Search messages", systemImage: "magnifyingglass") { showSearch = true }
                        .disabled(store.sendService == nil || store.isRecording)
                    if store.allowAutomation {
                        Toggle("Auto-play voice messages", systemImage: "speaker.wave.2",
                               isOn: $autoplay[store.chatId])
                    }
                    if canLink && store.allowAutomation {
                        Button("Inbox link", systemImage: "link") { showInboxLink = true }
                    }
                    if store.regularPeer != nil {
                        Button("New Secret Chat", systemImage: "lock") { confirmSecret = true }
                        Toggle("Send next photo or voice note once", isOn: $sendOnce)
                    }
                    if store.secret {
                        Text("Secret Chat · End-to-end encrypted on this device")
                    }
                    Menu("Disappearing messages · " + ChatPrivacy.duration(store.autoDelete)) {
                        Text(store.secret ? "After reading" : "After sending")
                        ForEach(ChatPrivacy.timers(secret: store.secret), id: \.self) { seconds in
                            Button {
                                store.setTimer(seconds)
                            } label: {
                                if seconds == store.autoDelete {
                                    Label(ChatPrivacy.duration(seconds), systemImage: "checkmark")
                                } else { Text(ChatPrivacy.duration(seconds)) }
                            }
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .disabled(store.sendService == nil || store.privacyBusy || store.isRecording || pickedItem != nil || store.secretStatus != nil)
                .accessibilityLabel("Chat settings and disappearing messages")
            }
        }
        .task { await store.load() }
        .onAppear { store.openChat() }
        .onChange(of: holdingNote) { _, holding in
            if !holding { cancelNote() }
        }
        .onDisappear {
            cancelNote()
            store.stopVoicePlayback()
            store.closeChat()
        }
        .onChange(of: pickedItem) { _, item in
            reviewingPhoto = item != nil
        }
        .sheet(isPresented: $reviewingPhoto, onDismiss: { pickedItem = nil }) {
            if let item = pickedItem, let service = store.sendService {
                TelegramPhotoReview(item: item, service: service, title: title, initialCaption: draft,
                                    requiresOnce: sendOnce) { original in
                    if draft == original { draft = "" }
                    sendOnce = false
                }
            } else {
                Text("Chat unavailable")
            }
        }
    }

    private func canCopy(_ row: MessageRow) -> Bool {
        row.canCopy && store.sendService != nil && !store.secret
    }

    // MARK: - Message Bubble

    @ViewBuilder
    private func messageBubble(for row: MessageRow) -> some View {
        VStack(alignment: row.isOutgoing ? .trailing : .leading, spacing: 6) {
            if let original = row.replyToID {
                HStack(spacing: 4) {
                    Image(systemName: "arrowshape.turn.up.left.fill")
                    if original != 0, let source = store.messages.first(where: { $0.id == original }),
                       canCopy(source), !source.mediaSpoiler, !source.text.isEmpty {
                        Text(verbatim: source.text).lineLimit(2)
                    } else {
                        Text("Reply to message")
                    }
                }.font(.caption).opacity(0.85)
            }
            if let photo = row.photo {
                TelegramMessagePhoto(photo: photo, spoiler: row.mediaSpoiler)
            }
            if row.voiceFile != nil {
                voiceNoteView(for: row)
            }
            if !row.text.isEmpty {
                richTextView(for: row)
            }
            if !row.reactions.isEmpty {
                Button { reactionTarget = row } label: {
                    Text(verbatim: row.reactions.map(\.label).joined(separator: "   "))
                        .font(.caption.bold()).multilineTextAlignment(.leading)
                }.buttonStyle(.plain)
            }
            if row.deliveryFailed {
                Label("Not delivered", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption.bold())
                    .foregroundStyle(.white)
            }
            Text(row.date.formatted(date: .omitted, time: .shortened))
                .font(.caption2)
                .foregroundStyle(row.isOutgoing ? Color.white.opacity(0.75) : Color.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(row.isOutgoing ? Color.blue : Color(.secondarySystemBackground),
                    in: RoundedRectangle(cornerRadius: 16))
        .foregroundStyle(row.isOutgoing ? .white : .primary)
        .modifier(TelegramSelection(allowed: canCopy(row)))
        .contextMenu {
            if row.canReply && store.secretStatus == nil {
                Button { reactionTarget = row } label: {
                    Label("React", systemImage: "face.smiling")
                }.disabled(store.isRecording || store.sendService == nil)
                Button { replyID = row.id } label: {
                    Label("Reply", systemImage: "arrowshape.turn.up.left")
                }.disabled(sendingText || store.isRecording || pickedItem != nil || noteStart != nil)
            }
            if row.canReply {
                Button(role: .destructive) { deletionTarget = row } label: {
                    Label("Delete…", systemImage: "trash")
                }.disabled(store.isRecording || store.sendService == nil)
            }
            if canCopy(row) && !row.text.isEmpty {
                Button {
                    UIPasteboard.general.string = row.text
                } label: {
                    Label("Copy Text", systemImage: "doc.on.doc")
                }
            }
        }
    }

    @ViewBuilder
    private func voiceNoteView(for row: MessageRow) -> some View {
        let isPlaying = store.isPlayingVoice(row.id)
        let isLoading = store.loadingVoiceMessageId == row.id
        Button {
            store.toggleVoicePlayback(for: row)
        } label: {
            HStack(spacing: 10) {
                if isLoading {
                    ProgressView()
                        .tint(row.isOutgoing ? .white : .blue)
                } else {
                    Image(systemName: isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.title2)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(isPlaying ? "Playing voice note" : "Voice note")
                        .font(.subheadline.weight(.medium))
                    Text(formatDuration(row.voiceDuration))
                        .font(.caption2)
                        .opacity(0.8)
                }
            }
            .padding(.vertical, 2)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func richTextView(for row: MessageRow) -> some View {
        if let attr = row.attributedText, row.codeBlocks.isEmpty {
            Text(attr)
                .tint(row.isOutgoing ? .white : .blue)
        } else {
            let segments = MessageSegment.parse(row.text, blocks: row.codeBlocks)
            VStack(alignment: .leading, spacing: 6) {
                ForEach(segments) { segment in
                    switch segment {
                    case .prose(_, let text):
                        if let prose = row.attributedProse(segment, in: segments) {
                            Text(prose).tint(row.isOutgoing ? .white : .blue)
                        } else {
                            markdownText(text, isOutgoing: row.isOutgoing)
                        }
                    case .code(_, let language, let code):
                        codeBlockView(language: language, code: code, isOutgoing: row.isOutgoing, canCopy: canCopy(row))
                    }
                }
            }
        }
    }

    private func markdownText(_ text: String, isOutgoing: Bool) -> some View {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace
        )
        let rendered = (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
        return Text(rendered)
            .tint(isOutgoing ? .white : .blue)
    }

    private func codeBlockView(language: String, code: String, isOutgoing: Bool, canCopy: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(language.isEmpty ? "code" : language)
                    .font(.caption2.monospaced())
                    .opacity(0.75)
                Spacer()
                if canCopy {
                    Button {
                        UIPasteboard.general.string = code
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.caption2)
                    }
                    .buttonStyle(.plain)
                }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(.system(.caption, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(8)
        .background(
            (isOutgoing ? Color.black.opacity(0.22) : Color(.tertiarySystemBackground)),
            in: RoundedRectangle(cornerRadius: 8)
        )
    }

    private func formatDuration(_ seconds: Int) -> String {
        let mins = seconds / 60
        let secs = seconds % 60
        return String(format: "%d:%02d", mins, secs)
    }

    /// Scroll to the newest message. Jumps on open, animates on new messages.
    private func scrollToBottom(_ proxy: ScrollViewProxy, animated: Bool) {
        guard let last = store.messages.last?.id else { return }
        DispatchQueue.main.async {
            if animated {
                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(last, anchor: .bottom) }
            } else {
                proxy.scrollTo(last, anchor: .bottom)
            }
        }
    }

    @ViewBuilder
    private func inlineButtons(for row: MessageRow) -> some View {
        ForEach(Array(row.buttonRows.enumerated()), id: \.offset) { _, buttons in
            HStack {
                ForEach(Array(buttons.enumerated()), id: \.offset) { _, button in
                    Button(button.text) {
                        Task { await store.tap(button, messageId: row.id) }
                    }
                    .buttonStyle(.bordered)
                    .font(.caption)
                }
            }
        }
    }

    private func cancelNote() {
        noteStart?.cancel()
        noteStart = nil
        store.cancelRecording()
    }

    private var composeBar: some View {
        HStack(spacing: 8) {
            if replyID == nil && store.sendService?.chat?.permissions.canSendPhotos == true {
                PhotosPicker(selection: $pickedItem, matching: .images) {
                    Image(systemName: "photo").font(.title3)
                }.disabled(store.isRecording || noteStart != nil)
            }
            Menu {
                ForEach(quickReplies, id: \.self) { reply in
                    Button(reply) { sendTelegramText(reply, fromDraft: false) }
                }
            } label: {
                Image(systemName: "bolt.fill").font(.title3)
            }
            TextField(isVoiceChat ? "Telegram message" : "Message", text: $draft)
                .textFieldStyle(.roundedBorder)
            if replyID == nil && draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                // Telegram sends recordings. It never streams to the gateway.
                Image(systemName: store.isRecording ? "waveform.circle.fill" : "mic.fill")
                    .font(.title2)
                    .foregroundStyle(store.isRecording ? .red : .blue)
                    .accessibilityLabel("Hold to send a Telegram voice note")
                    .allowsHitTesting(!LiveVoiceService.shared.callActive)
                    .opacity(LiveVoiceService.shared.callActive ? 0.35 : 1)
                    .scaleEffect(store.isRecording ? 1.25 : 1)
                    .animation(.spring(duration: 0.25), value: store.isRecording)
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .updating($holdingNote) { _, held, _ in held = true }
                            .onChanged { _ in
                                if noteStart == nil { noteStart = Task { await store.startTalking() } }
                            }
                            .onEnded { _ in
                                noteStart?.cancel()
                                noteStart = nil
                                let once = sendOnce
                                if store.isRecording { sendOnce = false }
                                store.stopTalkingAndSend(once: once)
                            }
                    )
            } else {
                Button {
                    sendTelegramText(draft, fromDraft: true)
                } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.title2)
                }
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(8)
        .background(.bar)
    }

    private func sendTelegramText(_ text: String, fromDraft: Bool) {
        guard !sendingText, let service = store.sendService else { return }
        let target = replyID
        if let target, !store.messages.contains(where: { $0.id == target && $0.canReply }) {
            store.privacyError = "The original message is unavailable. Cancel the reply to send separately."
            return
        }
        sendingText = true
        Task { @MainActor in
            defer { sendingText = false }
            do {
                try await service.sendTextMessage(text, replyingTo: target)
                if replyID == target { replyID = nil }
                if fromDraft && draft == text { draft = "" }
            } catch {
                store.privacyError = "Telegram could not send this message. Check the conversation before retrying."
            }
        }
    }


}

private struct TelegramSelection: ViewModifier {
    let allowed: Bool
    func body(content: Content) -> some View {
        if allowed { content.textSelection(.enabled) }
        else { content.textSelection(.disabled) }
    }
}

private extension MessageContent {
    var photoSpoiler: Bool {
        if case .messagePhoto(let photo) = self { return photo.hasSpoiler }
        return false
    }
}

private extension MessageContent {
    var codeBlocks: [MessageSegment.Preformatted] {
        let value: FormattedText
        switch self {
        case .messageText(let message): value = message.text
        case .messagePhoto(let message): value = message.caption
        case .messageVoiceNote(let message): value = message.caption
        default: return []
        }
        guard !value.containsSpoiler else { return [] }
        return value.entities.compactMap { entity in
            let language: String
            switch entity.type {
            case .textEntityTypePre: language = ""
            case .textEntityTypePreCode(let info): language = info.language
            default: return nil
            }
            return .init(offset: entity.offset, length: entity.length, language: language)
        }
    }
}

private extension MessageRow {
    // Native segments cover the entire original string. Keep links and styled
    // prose on either side of a copyable block, including repeated text.
    func attributedProse(_ segment: MessageSegment, in segments: [MessageSegment]) -> AttributedString? {
        guard let attributedText, !codeBlocks.isEmpty, case .prose(_, let prose) = segment else { return nil }
        var offset = 0
        for prior in segments.prefix(segment.id) {
            switch prior {
            case .prose(_, let text), .code(_, _, let text): offset += text.utf16.count
            }
        }
        guard let range = Range(NSRange(location: offset, length: prose.utf16.count), in: attributedText) else { return nil }
        return AttributedString(attributedText[range])
    }
}

private struct PhoneReactions: View {
    let service: SendMessageService
    @State private var picker: TelegramReactionPicker
    @Environment(\.dismiss) private var dismiss

    init(service: SendMessageService, chat: Int64, message: Int64) {
        self.service = service
        _picker = State(initialValue: TelegramReactionPicker(chat: chat, message: message))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                if let error = picker.error {
                    Text(error).foregroundStyle(.secondary)
                    Button("Reload") { Task { await picker.load(service.reactionOptions) } }
                } else if !picker.busy && picker.choices.isEmpty {
                    Text("No emoji reactions available")
                }
                if picker.busy { ProgressView() }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 72))]) {
                    ForEach(picker.choices, id: \.emoji) { choice in
                        Button {
                            Task {
                                if await picker.choose(choice, apply: service.changeReaction) { dismiss() }
                            }
                        } label: {
                            Text(verbatim: choice.label).font(.title3).frame(minHeight: 44)
                        }
                        .accessibilityLabel((choice.chosen ? "Remove " : "React with ") + choice.emoji)
                        .disabled(picker.busy)
                    }
                }
            }
            .padding()
            .navigationTitle("Reactions")
            .toolbar { Button("Done") { dismiss() } }
            .task { await picker.load(service.reactionOptions) }
        }
    }
}
