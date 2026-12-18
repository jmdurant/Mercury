//
//  LoginPage.swift
//  Mercury Watch App
//
//  Created by Marco Tammaro on 02/11/24.
//

import SwiftUI

struct WatchChatRow: View {
    let chat: ChatCellModel
    let vm: ChatListViewModel
    var linkedName: String?

    var body: some View {
        NavigationLink(value: chat) {
            VStack(alignment: .leading) {
                if let linkedName {
                    Label(linkedName, systemImage: "link").font(.caption).foregroundStyle(.secondary)
                }
                ChatCellView(model: chat) {
                    vm.didPressPin(on: chat)
                } onPressMuteButton: {
                    vm.didPressMute(on: chat)
                }
            }
        }
        .listItemTint(chat.isPinned ? .blue : nil)
    }
}

struct ChatListPage: View {
    
    @State private var vm: ChatListViewModel

    @State private var showFiltered = false
    @State private var showComposeOptions = false

    init(folder: ChatFolder) {
        let model: ChatListViewModel = AppState.shared.isMock
            ? ChatListViewModelMock()
            : ChatListViewModel(folder: folder)
        _vm = State(initialValue: model)
    }
    
    var body: some View {
        if vm.isLoading {
            ProgressView()
        } else {
            
            List {
                NavigationLink {
                    WatchAgentConversation()
                } label: {
                    Label("Talk to Agent", systemImage: "waveform")
                }
                ForEach(vm.chats.filter { $0.filterReason == nil }) { chat in
                    WatchChatRow(chat: chat, vm: vm)
                }
                let filtered = vm.chats.filter { $0.filterReason != nil }
                if !filtered.isEmpty {
                    Button(showFiltered ? "Hide filtered chats" : "Filtered chats (\(filtered.count))") {
                        showFiltered.toggle()
                    }
                    if showFiltered {
                        ForEach(filtered) { chat in WatchChatRow(chat: chat, vm: vm) }
                    }
                }
            }
            .listStyle(.carousel)
            .navigationTitle(vm.folder.title)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    // Menu is unavailable on watchOS; use a confirmation dialog
                    Button("New", systemImage: "square.and.pencil") {
                        showComposeOptions = true
                    }
                    .confirmationDialog("New", isPresented: $showComposeOptions) {
                        Button("New Chat", systemImage: "square.and.pencil") {
                            vm.didPressOnNewMessage()
                        }
                        Button("Secret Chat", systemImage: "lock.fill") {
                            vm.showNewSecretChat = true
                        }
                    }
                }
            }
            .sheet(isPresented: $vm.showNewMessage) {
                NewChatSubpage(isPresented: $vm.showNewMessage) { chatId in
                    AppState.shared.pendingNotificationChatId = chatId
                }
            }
            .sheet(isPresented: $vm.showNewSecretChat) {
                NewChatSubpage(
                    isPresented: $vm.showNewSecretChat,
                    onChatSelected: { chatId in
                        AppState.shared.pendingNotificationChatId = chatId
                    },
                    secretChat: true
                )
            }
        }
    }
}

#Preview(traits: .mock()) {
    NavigationStack {
        ChatListPage(folder: .main)
    }
}
