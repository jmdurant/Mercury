//
//  LoginPage.swift
//  Mercury Watch App
//
//  Created by Marco Tammaro on 02/11/24.
//

import SwiftUI

struct HomePage: View {
    
    @State private var vm: HomeViewModel

    private let node = OpenClawNodeService.shared
    @State private var selectedChat: OpenClawNodeService.OCAgent?
    private let app = AppState.shared
    @State private var login = false

    private var telegramReady: Bool { app.isMock || app.isAuthenticated == true }

    init() {
        let model: HomeViewModel = AppState.shared.isMock
            ? HomeViewModelMock()
            : HomeViewModel()
        _vm = State(initialValue: model)
    }
    
    var body: some View {
        NavigationStack(path: $vm.navigationPath) {
            List {
                if node.status == .connected {
                    NavigationLink { WatchAgentConversation() } label: {
                        Label("Talk to agent", systemImage: "waveform")
                    }.listItemTint(.blue)
                    Section("Message an agent") { GatewayChats(selection: $selectedChat) }
                } else {
                    if node.hasGateway {
                        Section("OpenClaw") { GatewayStatus() }
                    }
                    NavigationLink { GatewaySetup() } label: {
                        Label("Gateway setup", systemImage: "network")
                    }.listItemTint(.blue)
                    NavigationLink { GatewaySetup(discoverOnOpen: true) } label: {
                        Label("Find on Wi-Fi", systemImage: "wifi")
                    }
                    NavigationLink { WatchAgentConversation() } label: {
                        Label("Talk to agent", systemImage: "waveform")
                    }
                }
                NavigationLink { WatchAgentSettings() } label: {
                    Label("Agent settings", systemImage: "gearshape")
                }
                Section("Telegram") {
                    if telegramReady {
                        ForEach(app.folders, id: \.self) { folder in
                            NavigationLink(value: folder) {
                                Label(folder.title, systemImage: folder.iconName)
                            }.listItemTint(folder.color)
                        }
                        NavigationLink { SettingsPage() } label: {
                            UserCellView(model: vm.userCellModel)
                        }
                    } else {
                        Button("Connect Telegram") { login = true }
                    }
                }
            }
            .navigationDestination(item: $selectedChat) { agent in
                GatewayConversation(agentID: agent.id, name: agent.name)
            }
            .onChange(of: node.voiceGatewayIdentity) { _, _ in selectedChat = nil }
            .navigationTitle("OpenClaw")
            .sheet(isPresented: $login) { LoginPage() }
            .onChange(of: telegramReady) { _, ready in
                if ready { login = false }
                else { vm.navigationPath = NavigationPath() }
            }
            .toolbar {
                if telegramReady {
                    ToolbarItem(placement: .topBarTrailing) {
                        NavigationLink {
                            SearchPage { chatId in app.pendingNotificationChatId = chatId }
                        } label: { Image(systemName: "magnifyingglass") }
                    }
                }
            }
            .navigationDestination(for: ChatFolder.self) { folder in
                return ChatListPage(folder: folder)
            }
            .navigationDestination(for: ChatCellModel.self) { chat in
                if let id = chat.id {
                    ChatDetailPage(chatId: id)
                }
            }
            .onChange(of: telegramReady ? app.pendingNotificationChatId : nil, initial: true) { _, chatId in
                guard let chatId else { return }
                let stub = ChatCellModel(
                    id: chatId,
                    title: "",
                    time: "",
                    avatar: AvatarModel(),
                    isMuted: false,
                    isPinned: false
                )
                vm.navigationPath = NavigationPath()
                vm.navigationPath.append(ChatFolder.main)
                vm.navigationPath.append(stub)
                AppState.shared.pendingNotificationChatId = nil
            }
        }
    }
}


#Preview(traits: .mock()) {
    HomePage()
}
