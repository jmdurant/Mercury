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
    let photoFile: File?
    let voiceFile: File?
    let voiceDuration: Int
    let buttonRows: [[InlineKeyboardButton]]
    var protectedMedia = false
}

@Observable
final class ChatDetailStore: TDLibManagerProtocol {

    let chatId: Int64
    var messages: [MessageRow] = []
    private var deleted = Set<Int64>()
    var photoCache: [Int: UIImage] = [:]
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
    var isPTTChat = false
    private var recorder: RecorderService?
    private var recURL: URL?

    // Inline voice note playback
    var playingMessageId: Int64?
    var loadingVoiceMessageId: Int64?
    private var activePlayer: PlayerService?
    private var loadingPhotoIds: Set<Int> = []

    // Agent live voice — only offered in assistant chats
    let isAssistantChat: Bool

    init(chatId: Int64) {
        self.chatId = chatId
        self.isPTTChat = PTTStore.isPTTChat(chatId)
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
        case .updateMessageContent(let u) where u.chatId == chatId:
            // Streaming agent replies (and edits) change content in place.
            Task { @MainActor in updateContent(messageId: u.messageId, content: u.newContent) }
        case .updateMessageSendSucceeded(let u) where u.message.chatId == chatId:
            Task { @MainActor in replaceSentMessage(oldId: u.oldMessageId, with: u.message) }
        case .updateDeleteMessages(let u) where u.chatId == chatId && u.isPermanent:
            let deleted = Set(u.messageIds)
            Task { @MainActor in
                self.deleted.formUnion(deleted)
                for row in messages where deleted.contains(row.id) {
                    if let file = row.photoFile { photoCache[file.id] = nil }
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
        let built = row(from: message)
        if let idx = messages.firstIndex(where: { $0.id == oldId }) {
            messages[idx] = built
        } else if let idx = messages.firstIndex(where: { $0.id == message.id }) {
            messages[idx] = built
        }
    }

    @MainActor private func updateContent(messageId: Int64, content: MessageContent) {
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
            photoFile: parsed.photoFile,
            voiceFile: parsed.voiceFile,
            voiceDuration: parsed.voiceDuration,
            buttonRows: old.buttonRows)   // reply markup isn't in a content edit
    }

    private static func extractContent(_ content: MessageContent) -> (
        text: String,
        attributedText: AttributedString?,
        photoFile: File?,
        voiceFile: File?,
        voiceDuration: Int
    ) {
        switch content {
        case .messageText(let msg):
            let attr = msg.text.entities.isEmpty ? nil : msg.text.attributedString
            return (msg.text.text, attr, nil, nil, 0)
        case .messagePhoto(let msg):
            let file = msg.photo.sizes.last?.photo
            let caption = msg.caption.text
            let attr = msg.caption.entities.isEmpty ? nil : msg.caption.attributedString
            return (caption, attr, file, nil, 0)
        case .messageVoiceNote(let msg):
            let caption = msg.caption.text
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
                              isOutgoing: m.isOutgoing, photoFile: nil, voiceFile: nil, voiceDuration: 0,
                              buttonRows: [], protectedMedia: true)
        }
        let parsed = Self.extractContent(m.content)
        return MessageRow(
            id: m.id,
            text: parsed.text,
            attributedText: parsed.attributedText,
            date: Foundation.Date(timeIntervalSince1970: TimeInterval(m.date)),
            isOutgoing: m.isOutgoing,
            photoFile: parsed.photoFile,
            voiceFile: parsed.voiceFile,
            voiceDuration: parsed.voiceDuration,
            buttonRows: InlineButtonService.buttons(for: m))
    }

    @MainActor func loadPhotoIfNeeded(_ file: File) {
        guard photoCache[file.id] == nil, !loadingPhotoIds.contains(file.id) else { return }
        loadingPhotoIds.insert(file.id)
        Task {
            let image = await FileService.getImage(for: file)
            await MainActor.run {
                self.loadingPhotoIds.remove(file.id)
                if let image, self.messages.contains(where: { $0.photoFile?.id == file.id }) { self.photoCache[file.id] = image }
            }
        }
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
                                       isOutgoing: false, photoFile: nil, voiceFile: nil,
                                       voiceDuration: 0, buttonRows: []))
        }
    }

    func togglePTT() {
        isPTTChat.toggle()
        PTTStore.setPTTChat(chatId, enabled: isPTTChat)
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
            // getChatHistory returns a TDLib-chosen count that can be far smaller
            // than `limit` — on the first open of a chat it's often just the last
            // message. Page older (fromMessageId = oldest so far) until we have a
            // screenful or reach the top; otherwise the thread only fills in on a
            // second open.
            var collected: [Message] = []
            var fromMessageId: Int64 = 0
            for _ in 0..<10 {
                let history = try await TDLibManager.shared.client?.getChatHistory(
                    chatId: chatId, fromMessageId: fromMessageId, limit: 40, offset: 0, onlyLocal: false)
                let batch = history?.messages ?? []
                if batch.isEmpty { break }
                collected.append(contentsOf: batch)
                guard collected.count < 30, let oldest = batch.last?.id, oldest != 0 else { break }
                fromMessageId = oldest
            }
            messages = collected.reversed().filter { !deleted.contains($0.id) }.map { row(from: $0) }
        } catch {
            LoggerService(ChatDetailStore.self).log(error, level: .error)
        }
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

// MARK: - Markdown / Code-Block Splitter

private enum MessageSegment: Identifiable {
    case prose(id: Int, text: String)
    case code(id: Int, language: String, code: String)

    var id: Int {
        switch self {
        case .prose(let id, _), .code(let id, _, _): return id
        }
    }

    static func parse(_ raw: String) -> [MessageSegment] {
        guard raw.contains("```") else { return [.prose(id: 0, text: raw)] }
        let lines = raw.components(separatedBy: "\n")
        var segments: [MessageSegment] = []
        var buffer: [String] = []
        var inCode = false
        var language = ""
        var nextId = 0

        func flush() {
            guard !buffer.isEmpty else { return }
            let joined = buffer.joined(separator: "\n")
            if inCode {
                segments.append(.code(id: nextId, language: language, code: joined))
            } else {
                let trimmed = joined.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    segments.append(.prose(id: nextId, text: trimmed))
                }
            }
            nextId += 1
            buffer.removeAll()
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if inCode {
                    flush()
                    inCode = false
                    language = ""
                } else {
                    flush()
                    inCode = true
                    language = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                }
            } else {
                buffer.append(line)
            }
        }
        flush()
        return segments.isEmpty ? [.prose(id: 0, text: raw)] : segments
    }
}

struct ChatDetailScreen: View {

    let title: String
    let canMatchByTitle: Bool
    let canLink: Bool
    @State private var showInboxLink = false

    private var groupedAgent: OpenClawNodeService.OCAgent? {
        canLink && store.allowAutomation ? node.inboxAgent(for: store.chatId) : nil
    }
    @State private var store: ChatDetailStore
    @State private var draft = ""
    @State private var pickedItem: PhotosPickerItem?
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
                .onChange(of: store.messages.count) { _, _ in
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
            if let agent = linkedAgent, !store.isRecording {
                AgentVoiceControls(agentID: agent.id, linkedName: agent.name)
                    .id(agent.id)
                    .padding(.horizontal)
            }
            if let status = store.secretStatus {
                Text(status).font(.caption).padding()
            } else {
                if sendOnce {
                    Button("Next photo or voice note sends once · Cancel") { sendOnce = false }
                        .font(.caption).disabled(store.isRecording || pickedItem != nil)
                }
                composeBar.disabled(store.sendService == nil || pickedItem != nil)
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
        .sheet(isPresented: $showInboxLink) {
            NavigationStack {
                InboxLinkOptions(chatID: store.chatId)
                    .toolbar { Button("Done") { showInboxLink = false } }
            }
        }
        .sheet(isPresented: $showLiveVoice) {
            LiveVoiceView(isPresented: $showLiveVoice, chatId: store.chatId,
                          agentLabel: title, suggestedAgentID: linkedAgent?.id, grouped: groupedAgent != nil)
        }
        .toolbar {
            if isVoiceChat {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showLiveVoice = true
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                    }
                    .accessibilityLabel("Voice settings for \(title)")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    store.togglePTT()
                } label: {
                    Image(systemName: store.isPTTChat
                          ? "antenna.radiowaves.left.and.right.circle.fill"
                          : "antenna.radiowaves.left.and.right")
                        .foregroundStyle(store.isPTTChat ? Color.green : Color.secondary)
                }
                .disabled(!store.allowAutomation)
                .accessibilityLabel(store.isPTTChat ? "Disable Telegram voice note autoplay" : "Enable Telegram voice note autoplay")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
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
                    Image(systemName: store.autoDelete == 0 ? "ellipsis.circle" : "timer.circle.fill")
                        .foregroundStyle(store.autoDelete == 0 ? Color.secondary : Color.blue)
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
            guard let item else { return }
            Task { await sendPickedPhoto(item) }
        }
    }

    // MARK: - Message Bubble

    @ViewBuilder
    private func messageBubble(for row: MessageRow) -> some View {
        VStack(alignment: row.isOutgoing ? .trailing : .leading, spacing: 6) {
            if let photo = row.photoFile {
                photoView(for: photo)
            }
            if row.voiceFile != nil {
                voiceNoteView(for: row)
            }
            if !row.text.isEmpty {
                richTextView(for: row)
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
        .textSelection(.enabled)
        .contextMenu {
            if !row.text.isEmpty {
                Button {
                    UIPasteboard.general.string = row.text
                } label: {
                    Label("Copy Text", systemImage: "doc.on.doc")
                }
            }
        }
    }

    @ViewBuilder
    private func photoView(for file: File) -> some View {
        if let image = store.photoCache[file.id] {
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: 240, maxHeight: 280)
                .clipShape(RoundedRectangle(cornerRadius: 10))
        } else {
            RoundedRectangle(cornerRadius: 10)
                .fill(Color.black.opacity(0.08))
                .frame(width: 180, height: 140)
                .overlay(ProgressView())
                .onAppear { store.loadPhotoIfNeeded(file) }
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
        if let attr = row.attributedText, !row.text.contains("```") {
            Text(attr)
                .tint(row.isOutgoing ? .white : .blue)
        } else {
            let segments = MessageSegment.parse(row.text)
            VStack(alignment: .leading, spacing: 6) {
                ForEach(segments) { segment in
                    switch segment {
                    case .prose(_, let text):
                        markdownText(text, isOutgoing: row.isOutgoing)
                    case .code(_, let language, let code):
                        codeBlockView(language: language, code: code, isOutgoing: row.isOutgoing)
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

    private func codeBlockView(language: String, code: String, isOutgoing: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(language.isEmpty ? "code" : language)
                    .font(.caption2.monospaced())
                    .opacity(0.75)
                Spacer()
                Button {
                    UIPasteboard.general.string = code
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.caption2)
                }
                .buttonStyle(.plain)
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
            PhotosPicker(selection: $pickedItem, matching: .images) {
                Image(systemName: "photo").font(.title3)
            }
            Menu {
                ForEach(quickReplies, id: \.self) { reply in
                    Button(reply) { store.sendService?.sendTextMessage(reply) }
                }
            } label: {
                Image(systemName: "bolt.fill").font(.title3)
            }
            TextField(isVoiceChat ? "Telegram message" : "Message", text: $draft)
                .textFieldStyle(.roundedBorder)
            if draft.trimmingCharacters(in: .whitespaces).isEmpty {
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
                    let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { return }
                    store.sendService?.sendTextMessage(text)
                    draft = ""
                } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.title2)
                }
            }
        }
        .padding(8)
        .background(.bar)
    }

    private func sendPickedPhoto(_ item: PhotosPickerItem) async {
        let once = sendOnce
        let caption = draft
        defer { pickedItem = nil }
        guard let data = try? await item.loadTransferable(type: Data.self), let service = store.sendService else { return }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
        do {
            try data.write(to: url, options: [.atomic, .completeFileProtection])
            try await service.sendPhoto(fileURL: url, caption: caption, once: once)
            if draft == caption { draft = "" }
            sendOnce = false
        } catch {
            try? FileManager.default.removeItem(at: url)
            store.privacyError = "Telegram could not send this photo."
        }
    }
}
