import SwiftUI
import AgentCore

struct ChatsTab: View {
    @State var model = AppViewModel.shared
    @State var showFiltered = false
    var body: some View {
        NavigationStack(path: $model.telegramPath) {
            chatListView.navigationTitle("Chats")
        }
    }

    // MARK: - Chat List

    private var chatListView: some View {
        let agents = model.standaloneAgents
        let rows = model.visibleTelegramChats
        return List {
            if !model.hasGateway && model.telegramAuthState != .ready {
                Section("Get started") {
                    NavigationLink("Gateway setup") { GatewaySettings(fromInbox: true) }
                    NavigationLink("Connect Telegram") { TelegramAccount() }
                    Text("Connect either service to start chatting.").font(.caption)
                }
            } else if model.hasGateway && model.nodeStatus != .connected {
                NavigationLink("OpenClaw · " + model.nodeStatus.rawValue.capitalized) { GatewaySettings(fromInbox: true) }
            }
            chatSection("Pinned", rows: rows.filter { model.pinned($0) },
                        agents: agents.filter { model.pinned($0) })
            chatSection("Agents", rows: rows.filter { !model.pinned($0) && model.isAgentRow($0) },
                        agents: agents.filter { !model.pinned($0) })
            chatSection("Chats", rows: rows.filter { !model.pinned($0) && !model.isAgentRow($0) })
            if !model.filteredTelegramChats.isEmpty {
                Button(showFiltered ? "Hide filtered chats" : "Filtered chats (\(model.filteredTelegramChats.count))") {
                    showFiltered.toggle()
                }
                if showFiltered {
                    chatSection("Filtered chats", rows: model.filteredTelegramChats)
                }
            }
        }
        .overlay {
            if model.telegramAuthState == .ready && model.telegramChats.isEmpty && model.inboxAgents.isEmpty && !model.hasGateway {
                VStack(spacing: 8) {
                    if model.isLoadingChats { ProgressView() }
                    Text(model.isLoadingChats ? "Loading chats…" : "No chats yet")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .refreshable { model.refreshTelegramChats() }
        .navigationDestination(for: TelegramChatRow.self) { row in
            TelegramChatDetailView(chat: row)
        }
    }

    @ViewBuilder
    private func chatSection(_ title: String, rows: [TelegramChatRow], agents: [OpenClawAgent] = []) -> some View {
        if !rows.isEmpty || !agents.isEmpty {
            Section(title) {
                ForEach(agents) { agent in
                    NavigationLink {
                        GatewayChatScreen(agentID: agent.id, title: agent.name)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "face.smiling").foregroundStyle(.white)
                                .frame(width: 40, height: 40).background(Color.cyan).clipShape(Circle())
                            VStack(alignment: .leading) {
                                Text(agent.name).font(.headline)
                                Text("OpenClaw").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .contextMenu {
                        Button(model.pinned(agent) ? "Unpin" : "Pin") {
                            model.toggleAgentPin(agent.id)
                        }
                    }
                }
                ForEach(rows) { row in
                    NavigationLink(value: row) {
                        chatRowLabel(row)
                    }
                    .contextMenu {
                        if row.identity.filterReason == nil {
                            Button(model.pinned(row) ? "Unpin" : "Pin") { model.toggleInboxPin(row) }
                        }
                        if !row.secret && row.identity.filterReason == nil {
                            Button(model.assistantChatIds.contains(row.id) ? "Remove Agent Label" : "Mark as Agent") {
                                model.toggleAssistantChat(row.id)
                            }
                        }
                    }
                }
            }
        }
    }

    private func chatRowLabel(_ row: TelegramChatRow) -> some View {
        let isAgent = row.identity.filterReason == nil && model.isAgentRow(row)
        return HStack(spacing: 12) {
            Circle()
                .fill(isAgent ? Color.cyan : Color.blue)
                .frame(width: 40, height: 40)
                .overlay(
                    Text(String(row.identity.title.prefix(1)).uppercased())
                        .font(.headline)
                        .foregroundStyle(.white)
                )
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(row.displayTitle).font(.headline).lineLimit(1)
                    if isAgent {
                        Text("AI")
                            .font(.caption2.bold())
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.cyan.opacity(0.2))
                            .cornerRadius(4)
                    }
                }
                if let agent = model.groupedAgent(row) {
                    Text("Telegram + " + agent.name + " · OpenClaw").font(.caption).foregroundStyle(.secondary)
                }
                Text(row.identity.filterReason ?? row.subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            if row.unread > 0 {
                Text("\(row.unread)")
                    .font(.caption2.bold())
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.blue)
                    .foregroundStyle(.white)
                    .cornerRadius(10)
            }
        }
        .padding(.vertical, 2)
    }

}

struct TelegramAccount: View {
    @Environment(\.dismiss) var dismiss
    @State var model = AppViewModel.shared
    @State var phoneInput = ""
    @State var codeInput = ""
    @State var passwordInput = ""

    var body: some View {
        Group {
            switch model.telegramAuthState {
            case .ready:
                Form {
                    Text("Telegram connected")
                    Button("Sign out", role: .destructive) { model.logOutTelegram() }
                }
            case .waitPhone:
                phoneLoginView
            case .waitCode:
                codeLoginView
            case .waitPassword:
                passwordLoginView
            case .needsCredentials:
                missingCredentialsView
            case .connecting, .loggingOut, .idle:
                VStack(spacing: 16) {
                    ProgressView()
                    Text(model.telegramAuthState == .loggingOut ? "Logging out…" : "Connecting to Telegram…")
                        .foregroundStyle(.secondary)
                    if let err = model.telegramError {
                        Text(err).font(.caption).foregroundStyle(.red).multilineTextAlignment(.center)
                    }
                    Button("Retry") { model.startTelegram() }
                }
                .padding()
            }
        }
        .navigationTitle("Telegram")
        .onChange(of: model.telegramAuthState) { _, state in
            if state == .ready { dismiss() }
        }
        .onAppear {
            if model.telegramAuthState == .idle {
                model.startTelegram()
            }
        }
    }

    private var phoneLoginView: some View {
        Form {
            Section("Sign in to Telegram") {
                TextField("+15551234567", text: $phoneInput)
                Button("Send Code") { model.submitTelegramPhone(phoneInput) }
                    .disabled(phoneInput.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if let err = model.telegramError {
                Section { Text(err).foregroundStyle(.red).font(.caption) }
            }
        }
    }

    private var codeLoginView: some View {
        Form {
            Section("Verification Code") {
                TextField("5-digit Telegram code", text: $codeInput)
                Button("Verify Code") { model.submitTelegramCode(codeInput) }
                    .disabled(codeInput.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if let err = model.telegramError {
                Section { Text(err).foregroundStyle(.red).font(.caption) }
            }
        }
    }

    private var passwordLoginView: some View {
        Form {
            Section("Two-Step Verification Password") {
                SecureField("Telegram cloud password", text: $passwordInput)
                Button("Unlock") { model.submitTelegramPassword(passwordInput) }
                    .disabled(passwordInput.isEmpty)
            }
            if let err = model.telegramError {
                Section { Text(err).foregroundStyle(.red).font(.caption) }
            }
        }
    }

    private var missingCredentialsView: some View {
        Form {
            Section("Telegram API Credentials Required") {
                Text("Enter your Telegram API ID and API Hash from my.telegram.org (or build locally with SecretService.swift present).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("API ID", text: $model.telegramApiIdOverride)
                SecureField("API Hash", text: $model.telegramApiHashOverride)
                Button("Connect to Telegram") { model.startTelegram() }
            }
        }
    }
}

struct TelegramChatDetailView: View {
    let chat: TelegramChatRow
    @State var model = AppViewModel.shared
    @State var draft = ""

    @State var showOptions = false

    private var linkedAgent: String? { model.voiceAgent(for: chat) }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(model.activeChatMessages) { msg in
                            HStack {
                                if msg.isOutgoing { Spacer(minLength: 44) }
                                VStack(alignment: msg.isOutgoing ? .trailing : .leading, spacing: 4) {
                                    if msg.kind == "photo", let file = msg.fileId {
                                        TelegramPhoto(fileID: file).id(file)
                                    } else if msg.kind == "voice" {
                                        voiceButton(msg)
                                    }
                                    if !msg.text.isEmpty {
                                        Text(msg.text).font(.body)
                                    }
                                    if msg.failed == true { Text("Not delivered").font(.caption.bold()) }
                                    Text(formatTime(msg.date))
                                        .font(.caption2)
                                        .opacity(0.7)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(msg.isOutgoing ? Color.blue : Color.secondary.opacity(0.16))
                                .foregroundStyle(msg.isOutgoing ? .white : .primary)
                                .cornerRadius(14)
                                if !msg.isOutgoing { Spacer(minLength: 44) }
                            }
                            .id(msg.id)
                        }
                    }
                    .padding()
                }
                .onChange(of: model.activeChatMessages.count) { _, _ in
                    if let last = model.activeChatMessages.last?.id {
                        proxy.scrollTo(last, anchor: .bottom)
                    }
                }
            }

            if let error = model.telegramError {
                HStack {
                    Text(error).font(.caption).foregroundStyle(.red)
                    Spacer()
                    Button("Dismiss") { model.telegramError = nil }
                }.padding(.horizontal)
            }
            if let agent = model.groupedAgent(chat), model.recordingChat == nil {
                NavigationLink("OpenClaw chat · " + agent.name) {
                    GatewayChatScreen(agentID: agent.id, title: agent.name)
                }.disabled(model.callActive)
            }
            if chat.secret && model.state(for: chat) != "ready" {
                Text(model.state(for: chat) == "closed" ? "Secret Chat closed" : "Waiting for key exchange…")
                    .font(.caption).padding()
            } else { composer.padding(10) }
        }
        .navigationTitle(chat.displayTitle)
        .toolbar {
            ToolbarItem(placement: .automatic) {
                HStack(spacing: 4) {
                    if let id = linkedAgent, model.recordingChat == nil {
                        OpenTalkButton(agentID: id, name: model.agents.first { $0.id == id }?.name ?? id)
                    }
                    TelegramAutoplayIndicator(chat: chat)
                    Button { showOptions = true } label: {
                        Image(systemName: "ellipsis").frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Chat settings")
                    .disabled(model.recordingChat != nil)
                }
            }
        }
        .sheet(isPresented: $showOptions) {
            TelegramChatSettings(chat: chat, presented: $showOptions)
        }
        .onAppear { model.openTelegramChat(chat.id) }
        .onDisappear { model.closeTelegramChat() }
    }

    private func voiceButton(_ row: TelegramMessageRow) -> some View {
        let seconds = row.duration ?? 0
        let active = model.playingNote == row.playbackKey
        return Button {
            model.playNote(row)
        } label: {
            HStack {
                Image(systemName: active ? "xmark" : "play.fill")
                Text(active ? "Stop" : "Play voice note")
                Text(String(format: "%d:%02d", seconds / 60, seconds % 60))
            }
        }
        .buttonStyle(.plain)
        .disabled(model.callActive || model.recordingChat != nil)
    }

    @ViewBuilder private var composer: some View {
        if model.recordingChat == chat.id {
            HStack {
                Button("Cancel") { model.finishNote(send: false) }
                Spacer()
                if chat.canStartSecret {
                    Button("Send once") { model.finishNote(send: true, once: true) }
                } else { Text("Recording").foregroundStyle(.red) }
                Spacer()
                Button("Send voice") { model.finishNote(send: true) }.buttonStyle(.borderedProminent)
            }
        } else {
            HStack(spacing: 8) {
                Button { PlatformTelegram.choosePhoto(chat) } label: {
                    Text("Photo").frame(minHeight: 44)
                }.accessibilityLabel("Send photo")
                TextField(linkedAgent == nil ? "Message" : "Telegram message", text: $draft)
                    .textFieldStyle(.roundedBorder)
                if draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button { model.recordNote(chat: chat.id) } label: {
                        Text("Record").frame(minHeight: 44)
                    }
                    .disabled(model.callActive)
                    .accessibilityLabel("Record voice note")
                } else {
                    Button {
                        model.sendTelegramMessage(draft, to: chat.id)
                        draft = ""
                    } label: {
                        Image(systemName: "paperplane.fill").font(.title2).frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Send Telegram message")
                }
            }
        }
    }

    private func formatTime(_ unixSeconds: Int) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(unixSeconds))
        let fmt = DateFormatter()
        fmt.timeStyle = .short
        fmt.dateStyle = .none
        return fmt.string(from: date)
    }
}

struct TelegramPhoto: View {
    let fileID: Int
    @State var file: URL?
    @State var failed = false
    @State var expanded = false

    var body: some View {
        Group {
            if let file {
                AsyncImage(url: file) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().scaledToFit().frame(maxWidth: 260, maxHeight: 260)
                            .cornerRadius(8).onTapGesture { expanded = true }
                    case .failure: Button("Retry photo") { load() }
                    default: ProgressView()
                    }
                }
            } else if failed {
                Button("Retry photo") { load() }
            } else {
                ProgressView().frame(width: 130, height: 90)
            }
        }
        .onAppear { if file == nil && !failed { load() } }
        .sheet(isPresented: $expanded) {
            VStack {
                Button("Close") { expanded = false }
                AsyncImage(url: file) { phase in
                    switch phase {
                    case .success(let image): image.resizable().scaledToFit()
                    case .failure: Button("Retry photo") { expanded = false; load() }
                    default: ProgressView()
                    }
                }
            }
        }
    }

    private func load() {
        file = nil
        failed = false
        PlatformTelegram.fetchFile(fileID) { path in
            Task { @MainActor in
                if path.isEmpty { failed = true }
                else { file = URL(fileURLWithPath: path) }
            }
        }
    }
}

struct TelegramAutoplayIndicator: View {
    let chat: TelegramChatRow
    @State var model = AppViewModel.shared

    var body: some View {
        if !chat.secret && model.autoplayChats.contains(chat.id) {
            Text("🔊").font(.caption).accessibilityLabel("Voice message autoplay on")
        }
    }
}

struct TelegramChatSettings: View {
    let chat: TelegramChatRow
    @Binding var presented: Bool
    @State var model = AppViewModel.shared
    @State var agent = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Privacy") { TelegramPrivacyControls(chat: chat) }
                if !chat.secret {
                    if chat.identity.filterReason == nil {
                        Section("Inbox link") { InboxLinkOptions(chat: chat) }
                    }
                    Section("Voice notes") {
                        Toggle("Auto-play voice messages", isOn: Binding(
                            get: { model.autoplayChats.contains(chat.id) },
                            set: { model.setAutoplay($0, chat: chat.id) }
                        ))
                        Text("Plays new notes from this chat while the app is open. Pauses for live voice and recording.")
                            .font(.caption)
                    }
                    if model.groupedAgent(chat) == nil {
                        Section("OpenClaw voice") {
                            Button("Match chat name") { agent = "" }
                            if !model.agents.isEmpty {
                                ForEach(model.agents) { item in
                                    Button(item.name) { agent = item.id }
                                }
                            }
                            TextField("Or enter an agent ID", text: $agent)
                                .autocorrectionDisabled()
                                .textInputAutocapitalization(.never)
                            Button("Save voice link") {
                                model.linkAgent(agent, to: chat.id)
                                presented = false
                            }.disabled(model.callActive)
                            Text("Talk opens the linked agent. Text and voice notes stay in Telegram.")
                                .font(.caption)
                        }
                    }
                    Section("Device access") {
                        Toggle("Mark as agent", isOn: Binding(
                            get: { model.assistantChatIds.contains(chat.id) },
                            set: { enabled in
                                if enabled != model.assistantChatIds.contains(chat.id) { model.toggleAssistantChat(chat.id) }
                            }
                        ))
                        Text("Allows incoming commands from this chat under your app action and data permissions.")
                            .font(.caption)
                    }
                }
            }
            .navigationTitle("Chat settings")
            .toolbar { ToolbarItem(placement: .automatic) { Button("Done") { presented = false } } }
        }
        .onAppear { agent = model.linkedAgents[String(chat.id)] ?? "" }
    }
}

struct TelegramPrivacyControls: View {
    let chat: TelegramChatRow
    @State var model = AppViewModel.shared
    @State var choosing = false
    @State var confirm = false

    var body: some View {
        VStack(spacing: 10) {
            if chat.secret {
                Text("Secret Chat · End-to-end encrypted on this device").font(.caption)
                Text("No agents, autoplay or notification previews.").font(.caption)
            } else if chat.canStartSecret {
                if let created = model.newSecret, created.source == chat.id {
                    Text("Secret Chat created. Open the locked chat in Telegram.").font(.caption)
                } else if confirm {
                    Text("Start a separate encrypted chat on this device? This conversation stays as it is.").font(.caption)
                    Button("Start Secret Chat") { confirm = false; model.updatePrivacy(chat, timer: nil) }
                    Button("Cancel") { confirm = false }
                } else {
                    Button("New Secret Chat") { confirm = true }
                }
            }
            if !chat.secret || model.state(for: chat) == "ready" {
                Button("Disappearing messages") { choosing.toggle() }
                Text(ChatPrivacy.duration(model.timers[chat.id] ?? chat.timer)).font(.caption.bold())
                if choosing {
                    Text(chat.secret ? "New messages expire after reading." : "New messages expire after sending.")
                        .font(.caption)
                    ForEach(ChatPrivacy.timers(secret: chat.secret), id: \.self) { seconds in
                        Button(ChatPrivacy.duration(seconds)) {
                            choosing = false
                            model.updatePrivacy(chat, timer: seconds)
                        }
                    }
                }
            }
            if model.privacyBusy { ProgressView() }
            if let error = model.privacyError { Text(error).font(.caption).foregroundStyle(.red) }
        }
        .disabled(model.privacyBusy)
        .onAppear { model.privacyError = nil }
    }
}

struct InboxLinkOptions: View {
    let chat: TelegramChatRow
    @State var model = AppViewModel.shared

    var body: some View {
        let gateway = model.voiceGatewayIdentity
        let current = model.inbox.linkedAgent(chat.id, gateway: gateway)
        VStack(alignment: .leading, spacing: 6) {
            if let current {
                Text("Linked to " + (model.agents.first { $0.id == current }?.name ?? current))
                Button("Unlink from inbox") { model.setInboxLink(chat: chat.id, agent: nil) }
            } else if model.agents.isEmpty {
                Text("Connect OpenClaw to link an agent.").font(.caption)
            }
            ForEach(model.agents) { agent in
                if agent.id != current && model.inbox.linkedChat(agent.id, gateway: gateway) == nil {
                    Button("Link " + agent.name) { model.setInboxLink(chat: chat.id, agent: agent.id) }
                }
            }
            Text("One inbox entry with separate histories. Talk uses the linked agent. Device access stays unchanged.").font(.caption)
        }
        .disabled(model.callActive)
    }
}
