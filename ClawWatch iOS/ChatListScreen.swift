//
//  ChatListScreen.swift
//  ClawWatch iOS
//
//  Thin iOS-native list built directly on the shared TDLibManager.
//

import AgentCore
import SwiftUI
import TDLibKit

struct ChatRow: Identifiable, Hashable {
    let id: Int64
    let identity: TelegramChatIdentity
    var title: String { identity.title }
    let userID: Int64?
    let supergroupID: Int64?
    let subtitle: String
    let secret: Bool
    let unread: Int
    let date: Int

    init(chat: Chat) async {
        id = chat.id
        identity = await chat.listIdentity()
        userID = chat.listUserID
        supergroupID = chat.listSupergroupID
        secret = chat.isSecretConversation
        subtitle = secret ? "Secret Chat" : chat.lastMessage.map {
            $0.hidesPreview ? "Disappearing message" : String($0.content.description.characters)
        } ?? ""
        unread = chat.unreadCount
        date = chat.lastMessage?.date ?? 0
    }
}

@Observable
final class ChatListStore: TDLibManagerProtocol {

    var rows: [ChatRow] = []
    var isLoading = false
    @ObservationIgnored private var refreshWork: DispatchWorkItem?
    @ObservationIgnored private var loadRevision = 0
    @ObservationIgnored private var removedDuringLoad: Set<Int64> = []

    init() {
        TDLibManager.shared.subscribe(self)
    }
    deinit { TDLibManager.shared.unsubscribe(self) }

    func updateHandler(update: Update) {
        if let change = TelegramChatListChange(update, in: .chatListMain) {
            scheduleRefresh(change)
        } else {
            switch update {
            case .updateNewMessage, .updateChatReadInbox: scheduleRefresh()
            default: break
            }
        }
    }

    func connectionStateUpdate(state: ConnectionState) {}
    func authorizationStateUpdate(state: AuthorizationState) {
        if case .authorizationStateReady = state { scheduleRefresh() }
    }

    private func scheduleRefresh(_ change: TelegramChatListChange? = nil) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            switch change {
            case .remove(let id):
                guard self.isLoading || self.rows.contains(where: { $0.id == id }) else { return }
                self.rows.removeAll { $0.id == id }
                if self.isLoading { self.removedDuringLoad.insert(id) }
            case .user(let id) where !self.isLoading && !self.rows.contains(where: { $0.userID == id }):
                return
            case .supergroup(let id) where !self.isLoading && !self.rows.contains(where: { $0.supergroupID == id }):
                return
            default: break
            }
            guard self.refreshWork == nil else { return }
            let work = DispatchWorkItem { [weak self] in
                self?.refreshWork = nil
                Task { await self?.load() }
            }
            self.refreshWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
        }
    }

    @MainActor
    func load() async {
        guard AppState.shared.isAuthenticated == true else {
            loadRevision += 1
            isLoading = false
            rows = []
            return
        }
        loadRevision += 1
        let revision = loadRevision
        removedDuringLoad.removeAll()
        isLoading = true
        defer { if revision == loadRevision { isLoading = false } }
        do {
            let ids = try await TDLibManager.shared.client?.getChats(
                chatList: .chatListMain, limit: 50
            ).chatIds ?? []

            let loaded = await withTaskGroup(of: ChatRow?.self) { group in
                for id in ids {
                    group.addTask {
                        guard let chat = try? await TDLibManager.shared.client?.getChat(chatId: id),
                              chat.positions.activePosition(in: .chatListMain) != nil else { return nil }
                        return await ChatRow(chat: chat)
                    }
                }
                var rows: [ChatRow] = []
                for await row in group {
                    if let row { rows.append(row) }
                }
                return rows
            }
            guard revision == loadRevision else { return }
            rows = loaded.filter { !removedDuringLoad.contains($0.id) }
                .sorted { ($0.date, $0.id) > ($1.date, $1.id) }
        } catch {
            LoggerService(ChatListStore.self).log(error, level: .error)
        }
    }
}

extension Color {
    /// Carolina blue — the accent for agent chats.
    static let carolina = Color(red: 0.29, green: 0.61, blue: 0.83)
}

/// Pinned chats (local to this device).
enum PinStore {
    private static let key = "pinnedChatIds"
    static var pinned: Set<Int64> {
        Set((UserDefaults.standard.array(forKey: key) as? [Int64]) ?? [])
    }
    static func setPinned(_ id: Int64, _ on: Bool) {
        var s = pinned
        if on { s.insert(id) } else { s.remove(id) }
        UserDefaults.standard.set(Array(s), forKey: key)
    }
}

struct ChatListScreen: View {

    @Environment(\.scenePhase) private var scenePhase
    @State private var appState = AppState.shared
    @State private var store = ChatListStore()
    @State private var path: [ChatRow] = []
    @State private var draftBodyByChatId: [Int64: String] = [:]
    @State private var pendingShareText: String?
    @State private var showLogin = false
    @State private var selectedAgent: OpenClawNodeService.OCAgent?
    @State private var query = ""
    private let node = OpenClawNodeService.shared
    private let inbox = ConversationInbox.shared
    private var telegramReady: Bool { appState.isAuthenticated == true || appState.isMock }

    // Classification state, mirrored from the stores so the list updates live.
    @State private var pinned: Set<Int64> = PinStore.pinned
    @State private var agentChats: Set<Int64> = Set(AutoResponderStore.assistantChatIds())

    // "Set agent id" editor
    @State private var linking: ChatRow?
    @State private var editing: ChatRow?
    @State private var agentIdDraft = ""

    private func groupedAgent(_ row: ChatRow) -> OpenClawNodeService.OCAgent? {
        guard !row.secret, row.identity.filterReason == nil else { return nil }
        return node.inboxAgent(for: row.id)
    }

    private func isPinned(_ agent: OpenClawNodeService.OCAgent) -> Bool {
        inbox.isPinned(agent.id, gateway: node.voiceGatewayIdentity)
    }

    private func isPinned(_ row: ChatRow) -> Bool {
        pinned.contains(row.id) || groupedAgent(row).map { isPinned($0) } == true
    }

    private func isAgent(_ row: ChatRow) -> Bool {
        !row.secret && (agentChats.contains(row.id) || groupedAgent(row) != nil)
    }

    private var standaloneAgents: [OpenClawNodeService.OCAgent] {
        let linked = Set(store.rows.compactMap { groupedAgent($0)?.id })
        return node.inboxAgents.filter {
            !linked.contains($0.id) && (query.isEmpty || $0.name.localizedCaseInsensitiveContains(query))
        }
    }

    private var visibleRows: [ChatRow] { store.rows.filter { $0.identity.filterReason == nil } }
    private var filteredRows: [ChatRow] {
        store.rows.filter { $0.identity.filterReason != nil && (query.isEmpty || $0.title.localizedCaseInsensitiveContains(query)) }
    }
    private var matches: [ChatRow] {
        visibleRows.filter {
            query.isEmpty || $0.title.localizedCaseInsensitiveContains(query)
                || groupedAgent($0)?.name.localizedCaseInsensitiveContains(query) == true
        }
    }

    @ViewBuilder private var connections: some View {
        if !node.hasGateway && !telegramReady {
            Section {
                GatewayScanButton()
                NavigationLink { GatewaySetup() } label: {
                    Label("Gateway setup", systemImage: "network")
                }
                Button { showLogin = true } label: {
                    Label("Connect Telegram", systemImage: "paperplane")
                }
            } header: {
                Text("Get started")
            } footer: {
                Text("Connect either service to start chatting. Run openclaw qr on your gateway to get a setup code.")
            }
        } else if node.hasGateway && node.status != .connected {
            Section("OpenClaw") {
                if node.status == .idle || node.status == .error {
                    Button("Reconnect to OpenClaw", systemImage: "arrow.clockwise") { node.start() }
                } else {
                    Text(node.status == .pending ? "Awaiting gateway approval" : "Connecting to OpenClaw…")
                }
            }
        }
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if let shared = pendingShareText {
                    Section {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "square.and.arrow.up.circle.fill")
                                .foregroundStyle(.blue)
                                .font(.title3)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Select a Telegram chat to review shared text")
                                    .font(.caption.weight(.semibold))
                                Text(shared)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                            Spacer()
                            Button("Dismiss") { pendingShareText = nil }
                                .font(.caption)
                        }
                    }
                }
                connections
                let agents = standaloneAgents
                let rows = matches
                section("Pinned", rows.filter { isPinned($0) }, agents: agents.filter { isPinned($0) })
                section("Agents", rows.filter { !isPinned($0) && isAgent($0) }, agents: agents.filter { !isPinned($0) })
                section("Chats", rows.filter { !isPinned($0) && !isAgent($0) })
                if !filteredRows.isEmpty {
                    DisclosureGroup("Filtered chats (\(filteredRows.count))") {
                        ForEach(filteredRows) { row in
                            NavigationLink(value: row) { rowLabel(row) }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Chats")
            .searchable(text: $query, prompt: "Chats and agents")
            .sheet(isPresented: $showLogin) { LoginView() }
            .sheet(item: $linking) { row in
                NavigationStack {
                    InboxLinkOptions(chatID: row.id)
                        .toolbar { Button("Done") { linking = nil } }
                }
            }
            .overlay {
                if matches.isEmpty && filteredRows.isEmpty && standaloneAgents.isEmpty {
                    if !query.isEmpty && (telegramReady || node.status == .connected) {
                        ContentUnavailableView.search(text: query)
                    } else if telegramReady && !node.hasGateway {
                        if store.isLoading { ProgressView() }
                        else { ContentUnavailableView("No chats", systemImage: "bubble.left.and.bubble.right") }
                    }
                }
            }
            .refreshable { await store.load() }
            .task(id: telegramReady) {
                if !telegramReady {
                    path.removeAll()
                    draftBodyByChatId.removeAll()
                    await store.load()
                    if appState.pendingNotificationChatId != nil || hasPendingShare { showLogin = true }
                    return
                }
                showLogin = false
                await store.load()
                guard !Task.isCancelled else { return }
                loadPendingShares()
                openPendingDraft()
                openPendingNotification()
            }
            .navigationDestination(item: $selectedAgent) { agent in
                GatewayConversation(agentID: agent.id, name: agent.name)
            }
            .onChange(of: node.voiceGatewayIdentity) { _, _ in selectedAgent = nil }
            .onChange(of: scenePhase) { _, phase in
                guard phase == .active else { return }
                if telegramReady {
                    loadPendingShares()
                    openPendingDraft()
                    openPendingNotification()
                } else if hasPendingShare {
                    showLogin = true
                }
            }
            .onChange(of: appState.pendingNotificationChatId) { _, _ in
                openPendingNotification()
            }
            .onChange(of: path) { _, newPath in
                if !newPath.isEmpty, pendingShareText != nil {
                    pendingShareText = nil
                }
            }
            .navigationDestination(for: ChatRow.self) { row in
                ChatDetailScreen(
                    chatId: row.id,
                    title: row.title,
                    canMatchByTitle: row.identity.canMatchByTitle,
                    canLink: !row.secret && row.identity.filterReason == nil,
                    initialDraft: draftBodyByChatId[row.id] ?? pendingShareText ?? ""
                )
            }
            .alert("Agent id for \(editing?.title ?? "")",
                   isPresented: Binding(get: { editing != nil },
                                        set: { if !$0 { editing = nil } })) {
                TextField("agent id (e.g. nurse-claw)", text: $agentIdDraft)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                Button("Save") { saveAgentId() }
                Button("Cancel", role: .cancel) { editing = nil }
            } message: {
                Text("The id your voice server expects (?agent=…). This chat routes live voice to it.")
            }
        }
    }

    @ViewBuilder
    private func section(_ title: String, _ rows: [ChatRow], agents: [OpenClawNodeService.OCAgent] = []) -> some View {
        if !rows.isEmpty || !agents.isEmpty {
            Section(title) {
                ForEach(agents) { agent in
                    Button { selectedAgent = agent } label: {
                        HStack(spacing: 12) {
                            initialsCircle(agent.name, agent: true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(agent.name).font(.headline)
                                Text("OpenClaw").font(.subheadline).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
                        }
                        .padding(.vertical, 2)
                    }
                    .foregroundStyle(.primary)
                    .swipeActions(edge: .leading) { pinButton(agent) }
                    .contextMenu { pinButton(agent) }
                }
                ForEach(rows) { row in
                    NavigationLink(value: row) {
                        rowLabel(row)
                    }
                    .swipeActions(edge: .leading, allowsFullSwipe: true) {
                        Button {
                            togglePin(row)
                        } label: {
                            Label(isPinned(row) ? "Unpin" : "Pin",
                                  systemImage: isPinned(row) ? "pin.slash" : "pin")
                        }.tint(.yellow)
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        if !row.secret {
                            Button {
                                toggleAgent(row)
                            } label: {
                                Label(agentChats.contains(row.id) ? "Not agent" : "Agent",
                                      systemImage: agentChats.contains(row.id) ? "person.crop.circle.badge.xmark" : "brain")
                            }.tint(.carolina)
                        }
                    }
                    .contextMenu {
                        Button {
                            togglePin(row)
                        } label: {
                            Label(isPinned(row) ? "Unpin" : "Pin",
                                  systemImage: isPinned(row) ? "pin.slash" : "pin")
                        }
                        if !row.secret {
                            Button("Inbox link", systemImage: "link") { linking = row }
                            Button {
                                toggleAgent(row)
                            } label: {
                                Label(agentChats.contains(row.id) ? "Remove agent label" : "Mark as agent",
                                      systemImage: "brain")
                            }
                            if agentChats.contains(row.id) {
                                Button {
                                    agentIdDraft = LiveVoiceService.shared.agentId(forChat: row.id)
                                    editing = row
                                } label: {
                                    Label("Set agent id…", systemImage: "tag")
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func pinButton(_ agent: OpenClawNodeService.OCAgent) -> some View {
        Button(isPinned(agent) ? "Unpin" : "Pin", systemImage: isPinned(agent) ? "pin.slash" : "pin") {
            inbox.togglePin(agent.id, gateway: node.voiceGatewayIdentity)
        }.tint(.yellow)
    }

    private var hasPendingShare: Bool {
        let defaults = UserDefaults(suiteName: SharedDataStore.appGroupId)
        return defaults?.data(forKey: "pendingMercuryDraft") != nil
            || defaults?.stringArray(forKey: "pendingShares")?.isEmpty == false
    }

    private func loadPendingShares() {
        let defaults = UserDefaults(suiteName: SharedDataStore.appGroupId)
        guard let items = defaults?.stringArray(forKey: "pendingShares"), !items.isEmpty else { return }
        defaults?.removeObject(forKey: "pendingShares")
        let joined = items
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        if !joined.isEmpty {
            pendingShareText = joined
        }
    }

    private func openPendingNotification() {
        guard let chatId = appState.pendingNotificationChatId else { return }
        guard telegramReady else { showLogin = true; return }
        selectedAgent = nil
        if let row = store.rows.first(where: { $0.id == chatId }) {
            appState.pendingNotificationChatId = nil
            if path.last?.id != row.id { path.append(row) }
        } else if !store.isLoading {
            appState.pendingNotificationChatId = nil
            Task {
                guard let chat = try? await TDLibManager.shared.client?.getChat(chatId: chatId) else { return }
                let row = await ChatRow(chat: chat)
                await MainActor.run {
                    if path.last?.id != row.id { path.append(row) }
                }
            }
        }
    }

    private func openPendingDraft() {
        guard let pending = PendingMercuryDraft.consume(),
              let recipient = pending.recipientNames.first else { return }
        let normalized = recipient.folding(
            options: [.caseInsensitive, .diacriticInsensitive],
            locale: .current
        )
        guard !normalized.isEmpty, let row = visibleRows.first(where: {
            guard $0.identity.canMatchByTitle else { return false }
            let title = $0.title.folding(
                options: [.caseInsensitive, .diacriticInsensitive],
                locale: .current
            )
            return title == normalized || title.contains(normalized) || normalized.contains(title)
        }) else { return }
        draftBodyByChatId[row.id] = pending.body
        path.append(row)
    }

    private func rowLabel(_ row: ChatRow) -> some View {
        let isAgent = row.identity.filterReason == nil && isAgent(row)
        let agentId = LiveVoiceService.shared.agentId(forChat: row.id)
        return HStack(spacing: 12) {
            initialsCircle(row.title, agent: isAgent)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    if row.secret { Image(systemName: "lock.fill").foregroundStyle(.green) }
                    Text(row.title).font(.headline).lineLimit(1)
                    if isPinned(row) {
                        Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                if let agent = groupedAgent(row) {
                    Text("Telegram + " + agent.name + " · OpenClaw")
                        .font(.caption).foregroundStyle(Color.carolina).lineLimit(1)
                } else if isAgent && !agentId.isEmpty {
                    Text("agent: \(agentId)").font(.caption2).foregroundStyle(Color.carolina)
                } else {
                    Text(row.identity.filterReason ?? row.subtitle).font(.subheadline)
                        .foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer()
            if row.unread > 0 {
                Text("\(row.unread)")
                    .font(.caption2.bold())
                    .padding(6)
                    .background(.blue, in: Circle())
                    .foregroundStyle(.white)
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: - Actions

    private func togglePin(_ row: ChatRow) {
        if let agent = groupedAgent(row), isPinned(agent) {
            inbox.togglePin(agent.id, gateway: node.voiceGatewayIdentity)
            if !pinned.contains(row.id) { return }
        }
        let on = !pinned.contains(row.id)
        PinStore.setPinned(row.id, on)
        if on { pinned.insert(row.id) } else { pinned.remove(row.id) }
    }

    private func toggleAgent(_ row: ChatRow) {
        guard !row.secret else { return }
        let on = !agentChats.contains(row.id)
        AutoResponderStore.setAssistantChat(row.id, enabled: on)
        if on {
            agentChats.insert(row.id)
            // Seed an agent id from the title (editable via "Set agent id").
            var aid = LiveVoiceService.shared.agentId(forChat: row.id)
            if aid.isEmpty {
                guard row.identity.canMatchByTitle else {
                    agentIdDraft = ""
                    editing = row
                    return
                }
                aid = LiveVoiceService.defaultAgentId(fromTitle: row.title)
            }
            LiveVoiceService.shared.setAgentId(aid, forChat: row.id)
            LiveVoiceService.shared.registerAgent(id: aid, name: row.title)
        } else {
            agentChats.remove(row.id)
            let aid = LiveVoiceService.shared.agentId(forChat: row.id)
            if !aid.isEmpty { LiveVoiceService.shared.unregisterAgent(id: aid) }
        }
    }

    private func saveAgentId() {
        guard let row = editing else { return }
        let id = agentIdDraft.trimmingCharacters(in: .whitespaces)
        LiveVoiceService.shared.setAgentId(id, forChat: row.id)
        if !id.isEmpty { LiveVoiceService.shared.registerAgent(id: id, name: row.title) }
        editing = nil
    }

    private func initialsCircle(_ title: String, agent: Bool) -> some View {
        let initials = title.split(separator: " ").prefix(2)
            .compactMap { $0.first }.map(String.init).joined()
        return Circle()
            .fill((agent ? Color.carolina : Color.blue).gradient)
            .frame(width: 44, height: 44)
            .overlay(
                Group {
                    if agent { Image(systemName: "brain").foregroundStyle(.white) }
                    else { Text(initials.uppercased()).font(.headline).foregroundStyle(.white) }
                }
            )
    }
}
