//
//  LoginPage.swift
//  Mercury Watch App
//
//  Created by Marco Tammaro on 02/11/24.
//

import SwiftUI
import PhotosUI
import AgentCore

struct ChatDetailPage: View {
    
    @State private var photoItem: PhotosPickerItem?
    @State private var reviewPhoto = false
    @State private var vm: ChatDetailViewModel
    
    @State private var showLiveVoice = false
    @State private var showChatSettings = false
    @Bindable private var autoplay = PTTStore.shared

    init(chatId: Int64) {
        let model: ChatDetailViewModel = AppState.shared.isMock
            ? ChatDetailViewModelMock()
            : ChatDetailViewModel(chatId: chatId)
        _vm = State(initialValue: model)
    }
    
    var body: some View {
        
        ScrollViewReader { proxy in
            
            Group {
                if vm.isLoadingInitialMessages {
                    ProgressView()
                } else {
                    ScrollView {
                        
                        if vm.isLoadingMoreMessages {
                            ProgressView()
                        } else if !vm.historyEnded {
                            Button(vm.historyFailed ? "Retry history" : "Load more") {
                                vm.onPressLoadMore(proxy)
                            }
                        }
                        
                        messageList()
                            .onAppear { vm.onMessageListAppear(proxy) }
                            .padding(.vertical, 2)

                    }
                    .defaultScrollAnchor(.bottom)
                    // Land on the newest message on open, and follow new
                    // messages. Keyed on the last id so "Load more" (which
                    // prepends older messages) doesn't scroll to the bottom.
                    .onChange(of: vm.messages.last?.id) { _, _ in
                        guard let last = vm.messages.last?.id else { return }
                        withAnimation(.easeOut(duration: 0.2)) {
                            proxy.scrollTo(last, anchor: .bottom)
                        }
                    }
                }
            }
            .toolbar {
                
                if let avatar = vm.avatar {
                    ToolbarItem(placement: .topBarTrailing) {
                        AvatarView(model: avatar)
                            .onTapGesture {
                                vm.onPressAvatar()
                            }
                    }
                }
                
                ToolbarItem(placement: .topBarLeading) {
                    HStack(spacing: 8) {
                        Button("Search", systemImage: "magnifyingglass") {
                            vm.showSearchView = true
                        }
                        if vm.chatType != nil && !vm.isSecretChat {
                            Button {
                                vm.isAssistantChat.toggle()
                                AutoResponderStore.toggleAssistantChat(vm.chatId)
                                HapticService.messageSent()
                            } label: {
                                Image(systemName: vm.isAssistantChat ? "brain.fill" : "brain")
                                    .foregroundStyle(vm.isAssistantChat ? .green : .white)
                            }
                        }
                        Button {
                            vm.showAutoDeleteDialog = true
                        } label: {
                            Image(systemName: vm.autoDelete == 0 ? "timer" : "timer.circle.fill")
                                .foregroundStyle(vm.autoDelete == 0 ? .white : .green)
                        }
                        .disabled(vm.sendService == nil || vm.savingTimer || vm.secretChatState != nil)
                        .accessibilityLabel("Disappearing messages")
                    }
                    .font(.caption2)
                }

                ToolbarItemGroup(placement: .bottomBar) {
                    if !vm.isChatBlocked && vm.secretChatState == nil { toolbarActions() }
                }
            }
            .containerBackground(for: .navigation) {
                background()
            }
            .navigationTitle {
                HStack(spacing: 4) {
                    if vm.isSecretChat {
                        Image(systemName: "lock.fill")
                            .font(.caption2)
                            .foregroundStyle(.green)
                    }
                    Text(vm.chatName ?? "").lineLimit(1)
                    if vm.chatType != nil && !vm.isSecretChat && autoplay.shouldAutoPlay(in: vm.chatId) {
                        Image(systemName: "speaker.wave.2.fill")
                            .font(.caption2).foregroundStyle(.green)
                            .accessibilityLabel("Voice message autoplay on")
                    }
                }
                .foregroundStyle(.white)
            }
            .toolbarForegroundStyle(.white, for: .navigationBar)
            .onAppear(perform: vm.onOpenChat)
            .onDisappear(perform: vm.onCloseChat)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if #available(watchOS 11, *) {
                        Button("React", systemImage: "hand.thumbsup.fill") {
                            vm.onDoubleTapReact()
                        }
                        .handGestureShortcut(.primaryAction)
                        .hidden()
                    }
                }
            }
        }
        .overlay {
            if vm.isChatBlocked {
                blockView()
            }
        }
        .overlay(alignment: .top) {
            if let state = vm.secretChatState {
                Text(state)
                    .font(.caption2)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(.green.opacity(0.8), in: Capsule())
                    .padding(.top, 4)
            }
        }
        .onChange(of: photoItem) { _, item in reviewPhoto = item != nil }
        .sheet(isPresented: $reviewPhoto, onDismiss: { photoItem = nil }) {
            if let item = photoItem, let service = vm.sendService {
                TelegramPhotoReview(item: item, service: service, title: vm.chatName ?? service.chat?.title ?? "",
                                    initialCaption: "", requiresOnce: false) { _ in HapticService.messageSent() }
            } else {
                Text("Chat unavailable")
            }
        }
        .sheet(isPresented: $vm.showChatInfoView) {
            if let profileDetailType = vm.getProfileDetailPageType() {
                ProfileDetailPage(type: profileDetailType)
            }
        }
        .sheet(isPresented: $vm.showStickersView) {
            StickersPickerSubpage(
                isPresented: $vm.showStickersView,
                sendService: vm.sendService
            )
        }
        .sheet(isPresented: $vm.showAudioMessageView) {
            if let sendService = vm.sendService {
                VoiceNoteRecordSubpage(
                    isPresented: $vm.showAudioMessageView,
                    action: $vm.chatAction,
                    sendService: sendService
                )
            }
        }
        .sheet(isPresented: $vm.showQuickReply) {
            if let sendService = vm.sendService {
                QuickReplySubpage(
                    isPresented: $vm.showQuickReply,
                    sendService: sendService
                )
            }
        }
        .sheet(isPresented: $showChatSettings) {
            NavigationStack {
                List {
                    if vm.chatType != nil && !vm.isSecretChat {
                        Section {
                            Toggle("Auto-play voice messages", isOn: $autoplay[vm.chatId])
                        } footer: {
                            if !autoplay.isAutoPlayEnabled {
                                Text("Autoplay is paused in Settings → Walkie-Talkie.")
                            }
                        }
                    }
                    if vm.canLink {
                        NavigationLink("Inbox link") { InboxLinkOptions(chatID: vm.chatId) }
                    }
                }
                .navigationTitle("Chat settings")
            }
        }
        .sheet(isPresented: $showLiveVoice) {
            NavigationStack {
                if vm.canLink, let agent = OpenClawNodeService.shared.inboxAgent(for: vm.chatId) {
                    GatewayConversation(agentID: agent.id, name: agent.name)
                } else {
                    WatchAgentConversation(chatId: vm.chatId, chatTitle: vm.chatName ?? "", canMatchByTitle: vm.canMatchByTitle)
                }
            }
        }
        .sheet(isPresented: $vm.showPTTView) {
            if let sendService = vm.sendService {
                PTTTalkSubpage(vm: PTTTalkViewModel(sendService: sendService))
            }
        }
        .sheet(isPresented: $vm.showSearchView) {
            TelegramSearchList(search: .apple(chat: vm.chatId, secret: vm.isSecretChat), deleted: vm.deletedMessageIDs) { vm.activeSearch = $0 }
        }
        .confirmationDialog("Disappearing Messages", isPresented: $vm.showAutoDeleteDialog) {
            ForEach(ChatPrivacy.timers(secret: vm.isSecretChat), id: \.self) { seconds in
                Button(ChatPrivacy.duration(seconds)) { vm.setAutoDelete(seconds) }
            }
        } message: {
            Text(ChatPrivacy.duration(vm.autoDelete) + (vm.isSecretChat ? " · After reading" : " · After sending"))
        }
        .alert("Telegram couldn’t send this message", isPresented: $vm.showSendFailure) {
            if let target = vm.failedReplyId, vm.deletedMessageIDs.contains(target) {
                Button("Send separately") {
                    if let text = vm.failedText { vm.submitText(text, replyingTo: nil) }
                }
            } else {
                Button("Retry") {
                    if let text = vm.failedText { vm.submitText(text, replyingTo: vm.failedReplyId) }
                }
            }
            Button("Discard", role: .destructive) { vm.discardFailedText() }
            Button("Later", role: .cancel) {}
        } message: {
            if let target = vm.failedReplyId, vm.deletedMessageIDs.contains(target) {
                Text("The original message was removed. Send as a new message?\n" + (vm.failedText ?? ""))
            } else {
                Text(vm.failedText ?? "")
            }
        }
        .alert("Telegram couldn’t change this reaction.", isPresented: $vm.reactionFailed) { Button("OK") {} }
        .alert("Telegram did not change the timer.", isPresented: $vm.timerFailed) {
            Button("OK") {}
        }
        .sheet(isPresented: $vm.showLocationView) {
            if let sendService = vm.sendService {
                SendLocationSubpage(
                    vm: SendLocationViewModel(sendService: sendService),
                    isPresented: $vm.showLocationView
                )
            }
        }
        .sheet(isPresented: $vm.showOptionsView) {
            if let messageId = vm.selectedMessage?.id, let sendService = vm.sendService {
                MessageOptionsSubpage(
                    isPresented: $vm.showOptionsView,
                    model: .init(
                        chatId: vm.chatId,
                        messageId: messageId,
                        sendService: sendService,
                        chatType: vm.chatType
                    ),
                    onReply: {
                        vm.showOptionsView = false
                        vm.onPressTextInsert(replyingTo: messageId)
                    }
                )
            }
        }
    }
    
    @ViewBuilder
    func messageList() -> some View {
        let rows = vm.messages
        ForEach(Array(rows.enumerated()), id: \.element.id) { index, message in
            if index > 0, !Calendar.current.isDate(rows[index - 1].date, inSameDayAs: message.date) {
                Text(LocalizedStringKey(message.date.dayDescription))
                    .font(.caption2).foregroundStyle(.secondary)
            }
            MessageView(model: message)
                .id(message.id)
                .scrollTransition(.animated.threshold(.visible(0.2))) { content, phase in
                    content
                        .scaleEffect(phase.isIdentity ? 1 : 0.7)
                        .opacity(phase.isIdentity ? 1 : 0)
                }
                .onAppear {
                    vm.onMessageAppear(message)
                }
                .onTapGesture(count: 2) {
                    vm.onDublePressOf(message)
                }
        }
    }
    
    @ViewBuilder
    func toolbarActions() -> some View {
        if vm.chatType != nil && !vm.isSecretChat {
            Button("Chat settings", systemImage: "ellipsis.circle") { showChatSettings = true }
        }
        if vm.canLink, let agent = OpenClawNodeService.shared.inboxAgent(for: vm.chatId) {
            Button(agent.name, systemImage: "waveform") { showLiveVoice = true }
        } else if !vm.isSecretChat && (vm.isAssistantChat || !LiveVoiceService.shared.agentId(forChat: vm.chatId).isEmpty
            || (vm.canMatchByTitle && OpenClawNodeService.shared.agent(forChatTitle: vm.chatName ?? "") != nil)) {
            Button("Agent voice", systemImage: "waveform") { showLiveVoice = true }
        }

        if vm.canSendText ?? false {
            Button("Quick", systemImage: "bolt.fill") {
                vm.showQuickReply = true
            }
        }

        if vm.canSendText ?? false {
            Button(vm.failedText == nil ? "Text" : "Unsent", systemImage: "keyboard.fill") {
                vm.onPressTextInsert()
            }
            .disabled(vm.sendingText)
        }
        
        if vm.canSendVoiceNotes ?? false {
            Button("Record", systemImage: "mic.fill") {
                vm.onPressVoiceRecording()
            }
            .controlSize(.large)
            .background {
                Circle().foregroundStyle(.ultraThinMaterial)
            }
        }

        if !vm.isSecretChat && (vm.canSendVoiceNotes ?? false) {
            Button("Walkie-Talkie", systemImage: "mic.and.signal.meter") {
                vm.showPTTView = true
            }
        }
        
        if vm.canSendText ?? false {
            Button("Location", systemImage: "location.fill") {
                vm.onPressLocation()
            }
        }

        if vm.sendService?.chat?.permissions.canSendPhotos == true && vm.secretChatState == nil {
            PhotosPicker(selection: $photoItem, matching: .images) {
                Label("Photo", systemImage: "photo")
            }
        }

        if vm.canSendStickers ?? false {
            Button("Stickers", systemImage: "face.smiling.inverse") {
                vm.onPressStickersSelection()
            }
        }
    }
    
    @ViewBuilder
    func background() -> some View {
        
        let gradient = Gradient(
            colors: [
                .bgBlue,
                .bgBlue.opacity(0.2)
            ]
        )
        
        Rectangle()
            .foregroundStyle(gradient)
    }
    
    @ViewBuilder
    private func blockView() -> some View {
        VStack {
            Text("You've blocked this user. Messaging is currently disabled.")
                .foregroundStyle(.secondary)
                .padding(.bottom)
                .multilineTextAlignment(.center)
            
            Button(action: vm.unblockUser, label: {
                Label("Unblock", systemImage: "lock.open.fill")
            })
            .tint(.red)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .background {
            Rectangle()
                .fill(.thinMaterial)
                .ignoresSafeArea()
        }
        
    }
    
}

#Preview(traits: .mock()) {
    NavigationView {
        ChatDetailPage(chatId: 0)
    }
}
