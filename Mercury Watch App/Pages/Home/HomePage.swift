//
//  LoginPage.swift
//  Mercury Watch App
//
//  Created by Marco Tammaro on 02/11/24.
//

import AgentCore
import SwiftUI

struct HomePage: View {
    
    @State private var vm: HomeViewModel

    private let node = OpenClawNodeService.shared
    @State private var selectedChat: OpenClawNodeService.OCAgent?
    private let app = AppState.shared
    private let inbox = ConversationInbox.shared
    @State private var recent: ChatListViewModel?
    @State private var showFiltered = false
    @State private var login = false
    @State private var voice = LiveVoiceService.shared

    private var telegramReady: Bool { app.isMock || app.isAuthenticated == true }

    init() {
        let model: HomeViewModel = AppState.shared.isMock
            ? HomeViewModelMock()
            : HomeViewModel()
        _vm = State(initialValue: model)
    }
    
    private func grouped(_ row: ChatCellModel) -> OpenClawNodeService.OCAgent? {
        guard let id = row.id, !row.isSecretChat, row.filterReason == nil else { return nil }
        return node.inboxAgent(for: id)
    }

    @ViewBuilder private var inboxRows: some View {
        let rows = recent?.chats ?? []
        let visible = rows.filter { $0.filterReason == nil }
        let filtered = rows.filter { $0.filterReason != nil }
        let linked = Set(visible.compactMap { grouped($0)?.id })
        let agents = node.inboxAgents.filter { !linked.contains($0.id) }
        let byRole = visible.filter { !$0.isPinned }
        let agentChats = byRole.filter { row in
            grouped(row) != nil || (!row.isSecretChat && row.id.map(AutoResponderStore.isAssistantChat) == true)
        }
        let agentIDs = Set(agentChats.compactMap(\.id))
        group("Pinned", agents: agents.filter { inbox.isPinned($0.id, gateway: node.voiceGatewayIdentity) },
              rows: visible.filter(\.isPinned))
        group("Agents", agents: agents.filter { !inbox.isPinned($0.id, gateway: node.voiceGatewayIdentity) },
              rows: agentChats)
        group("Chats", agents: [], rows: byRole.filter { !agentIDs.contains($0.id ?? 0) })
        if !filtered.isEmpty {
            Button(showFiltered ? "Hide filtered chats" : "Filtered chats (\(filtered.count))") {
                showFiltered.toggle()
            }
            if showFiltered { group("Filtered chats", agents: [], rows: filtered) }
        }
    }

    @ViewBuilder private func group(_ title: String, agents: [OpenClawNodeService.OCAgent], rows: [ChatCellModel]) -> some View {
        if !agents.isEmpty || !rows.isEmpty {
            Section(title) {
                ForEach(agents) { agent in
                    Button { selectedChat = agent } label: {
                        Label(agent.name, systemImage: "waveform")
                    }
                    .listItemTint(.blue)
                    .swipeActions {
                        Button(inbox.isPinned(agent.id, gateway: node.voiceGatewayIdentity) ? "Unpin" : "Pin") {
                            inbox.togglePin(agent.id, gateway: node.voiceGatewayIdentity)
                        }.tint(.orange)
                    }
                }
                if let recent {
                    ForEach(rows) { row in
                        WatchChatRow(chat: row, vm: recent, linkedName: grouped(row)?.name)
                    }
                }
            }
        }
    }

    var body: some View {
        NavigationStack(path: $vm.navigationPath) {
            List {
                if !node.hasGateway && !telegramReady {
                    NavigationLink { GatewaySetup() } label: {
                        Label("Gateway setup", systemImage: "network")
                    }
                    Button("Connect Telegram") { login = true }
                } else if node.hasGateway && node.status != .connected {
                    if node.status == .idle || node.status == .error {
                        Button("Reconnect") { node.start() }
                    } else {
                        Text(node.status == .pending ? "Awaiting approval" : "Connecting…")
                    }
                    if !node.lastEvent.isEmpty {
                        Text(node.lastEvent)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                inboxRows
                NavigationLink { WatchAgentConversation() } label: {
                    Label("Talk", systemImage: "waveform")
                }
                if telegramReady {
                    Section("Folders") {
                        ForEach(app.folders, id: \.self) { folder in
                            NavigationLink(value: folder) {
                                Label(folder.title, systemImage: folder.iconName)
                            }.listItemTint(folder.color)
                        }
                    }
                }
                NavigationLink { WatchAgentSettings() } label: {
                    Label("Settings", systemImage: "gearshape")
                }
            }
            .navigationDestination(item: $selectedChat) { agent in
                GatewayConversation(agentID: agent.id, name: agent.name)
            }
            .onChange(of: node.voiceGatewayIdentity) { _, _ in selectedChat = nil }
            .navigationTitle("Chats")
            .sheet(isPresented: $login) { LoginPage() }
            .sheet(isPresented: $voice.showPushToTalk) {
                NavigationStack { WatchAgentConversation() }
            }
            .onChange(of: telegramReady, initial: true) { _, ready in
                if ready {
                    login = false
                    recent = app.isMock ? ChatListViewModelMock() : ChatListViewModel(folder: .main)
                } else {
                    recent = nil
                    vm.navigationPath = NavigationPath()
                }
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
                selectedChat = nil
                vm.navigationPath = NavigationPath()
                vm.navigationPath.append(stub)
                AppState.shared.pendingNotificationChatId = nil
            }
        }
    }
}


#Preview(traits: .mock()) {
    HomePage()
}
