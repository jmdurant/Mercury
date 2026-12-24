import SwiftUI
import AgentCore

struct ChatsTab: View {
    @State var model = AppViewModel.shared
    @State var showFiltered = false
    @State var linkingChat: TelegramChatRow?
    @State var showLinks = false
    @State var editVoice = false
    @State var query = ""
    var body: some View {
        NavigationStack(path: $model.telegramPath) {
            chatListView.navigationTitle("Chats")
        }
    }

    // MARK: - Chat List

    private var chatListView: some View {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let agents = model.standaloneAgents.filter { term.isEmpty || $0.name.localizedCaseInsensitiveContains(term) }
        let rows = model.visibleTelegramChats.filter { row in
            term.isEmpty || row.identity.title.localizedCaseInsensitiveContains(term)
                || model.groupedAgent(row)?.name.localizedCaseInsensitiveContains(term) == true
        }
        let filtered = model.filteredTelegramChats.filter { term.isEmpty || $0.identity.title.localizedCaseInsensitiveContains(term) }
        return List {
            if let shared = model.pendingShares.first {
                SharedTelegramText(text: shared, add: nil)
            }
            if !model.telegramChats.isEmpty || !model.inboxAgents.isEmpty || !query.isEmpty {
                HStack {
                    TextField("Chats and agents", text: $query).textFieldStyle(.roundedBorder)
                    if !query.isEmpty { Button("Clear") { query = "" } }
                }
                if !term.isEmpty && agents.isEmpty && rows.isEmpty && filtered.isEmpty {
                    Text("No matching chats or agents")
                }
            }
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
            if !filtered.isEmpty {
                Button(showFiltered ? "Hide filtered chats" : "Filtered chats (\(filtered.count))") {
                    showFiltered.toggle()
                }
                if showFiltered {
                    chatSection("Filtered chats", rows: filtered)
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
        .sheet(isPresented: $showLinks) {
            if let chat = linkingChat {
                NavigationStack {
                    Form {
                        if let current = model.visibleTelegramChats.first(where: { $0.id == chat.id && !$0.secret }) {
                            Section(current.displayTitle) {
                                if editVoice && model.groupedAgent(current) == nil {
                                    VoiceLinkOptions(chat: current, presented: $showLinks)
                                } else {
                                    InboxLinkOptions(chat: current)
                                }
                            }
                        } else {
                            Text("This chat is no longer available for linking.")
                        }
                    }
                    .navigationTitle(editVoice ? "OpenClaw voice" : "Inbox link")
                    .toolbar { ToolbarItem(placement: .automatic) { Button("Done") { showLinks = false } } }
                }
            }
        }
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
                            Button("Inbox link") {
                                linkingChat = row
                                editVoice = false
                                showLinks = true
                            }
                            if model.assistantChatIds.contains(row.id) && model.groupedAgent(row) == nil {
                                Button("Set agent ID") {
                                    linkingChat = row
                                    editVoice = true
                                    showLinks = true
                                }
                            }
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

struct SharedTelegramText: View {
    let text: String
    let add: (() -> Void)?
    @State var model = AppViewModel.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(add == nil ? "Choose a Telegram chat to review" : "Shared text").font(.headline)
            Text(verbatim: text).font(.caption).lineLimit(3)
            HStack {
                if let add {
                    Button("Add to draft") {
                        guard model.pendingShares.first == text else { return }
                        add()
                        model.pendingShares.removeFirst()
                    }.buttonStyle(.borderedProminent)
                }
                Button("Dismiss share") {
                    if model.pendingShares.first == text { model.pendingShares.removeFirst() }
                }.buttonStyle(.bordered)
            }
        }
    }
}

struct TelegramChatDetailView: View {
    let chat: TelegramChatRow
    @State var model = AppViewModel.shared
    @State var draft = ""
    @State var sendingText = false
    @State var replyID: Int64?

    @State var showOptions = false
    @State var deletionTarget: TelegramMessageRow?
    @State var showDelete = false
    @State var reactionID: Int64?
    @State var showReactions = false

    private var linkedAgent: String? { model.voiceAgent(for: chat) }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 8) {
                        if model.historyLoading {
                            ProgressView()
                        } else if !model.historyEnded {
                            Button(model.historyFailed ? "Retry history" : "Load older messages") {
                                let anchor = model.activeChatMessages.first?.id
                                Task { @MainActor in
                                    await model.loadOlderMessages(chat.id)
                                    if let anchor, model.activeChatId == chat.id, model.activeChatMessages.first?.id != anchor {
                                        proxy.scrollTo(anchor, anchor: .top)
                                    }
                                }
                            }
                        }
                        ForEach(model.activeChatMessages) { msg in
                            HStack {
                                if msg.isOutgoing { Spacer(minLength: 44) }
                                VStack(alignment: msg.isOutgoing ? .trailing : .leading, spacing: 4) {
                                    if let original = msg.replyToID {
                                        HStack(spacing: 4) {
                                            Image(systemName: "arrowshape.turn.up.left.fill")
                                            if original != 0, !chat.secret,
                                               let source = model.activeChatMessages.first(where: { $0.chatId == chat.id && $0.id == original }),
                                               source.canCopy == true, source.mediaSpoiler != true, !source.text.isEmpty {
                                                Text(verbatim: source.text).lineLimit(2)
                                            } else {
                                                Text("Reply to message")
                                            }
                                        }.font(.caption).opacity(0.85)
                                    }
                                    if msg.kind == "photo", let file = msg.fileId {
                                        if msg.mediaSpoiler == true {
                                            SpoilerPhoto(fileID: file).id("\(msg.playbackKey):\(file)")
                                        } else {
                                            TelegramPhoto(fileID: file).id(file)
                                        }
                                    } else if msg.kind == "voice" {
                                        voiceButton(msg)
                                    }
                                    if !msg.text.isEmpty {
                                        let copyAllowed = msg.canCopy == true && !chat.secret
                                        MessageBody(text: msg.text, blocks: msg.blocks ?? [], canCopy: copyAllowed) { id in
                                            model.copyTelegramText(msg, codeID: id)
                                        }
                                    }
                                    if let rows = msg.buttonRows, !chat.secret {
                                        ForEach(Array(rows.enumerated()), id: \.offset) { _, buttons in
                                            ScrollView(.horizontal) {
                                                HStack {
                                                    ForEach(buttons, id: \.self) { button in
                                                        Button { model.tapTelegramButton(button, on: msg) } label: {
                                                            Text(verbatim: button.label).font(.caption)
                                                        }.buttonStyle(.bordered)
                                                    }
                                                }
                                            }
                                        }
                                    }
                                    if let values = msg.reactions, !values.isEmpty {
                                        Button {
                                            reactionID = msg.id
                                            showReactions = true
                                        } label: {
                                            Text(verbatim: values.map(\.label).joined(separator: "   ")).font(.caption.bold())
                                        }.buttonStyle(.plain)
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
                                .contextMenu {
                                    if msg.canReply == true {
                                        Button("Delete…", role: .destructive) {
                                            deletionTarget = msg
                                            showDelete = true
                                        }.disabled(model.recordingChat != nil || msg.deletionSession == nil)
                                        Button("React") {
                                            reactionID = msg.id
                                            showReactions = true
                                        }.disabled(model.recordingChat != nil)
                                        Button("Reply") { replyID = msg.id }
                                            .disabled(sendingText || model.recordingChat != nil)
                                    }
                                }
                                if !msg.isOutgoing { Spacer(minLength: 44) }
                            }
                            .id(msg.id)
                        }
                    }
                    .padding()
                }
                .onChange(of: model.activeChatMessages.last?.id) { _, _ in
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
            } else {
                if let shared = model.pendingShares.first, model.recordingChat == nil {
                    SharedTelegramText(text: shared) {
                        draft += (draft.isEmpty || draft.hasSuffix("\n") ? "" : "\n") + shared
                    }.padding(.horizontal)
                }
                if let replyID {
                    let target = model.activeChatMessages.first { $0.id == replyID && $0.chatId == chat.id && $0.canReply == true }
                    HStack {
                        if let target {
                            Text(verbatim: target.text.isEmpty || target.mediaSpoiler == true || target.canCopy != true || chat.secret ? "Replying to message" : target.text)
                                .lineLimit(1)
                        } else {
                            Text("Message unavailable. Cancel reply to send separately.")
                        }
                        Spacer()
                        Button("Cancel reply") { self.replyID = nil }.disabled(sendingText)
                    }.font(.caption).padding(.horizontal)
                }
                composer.padding(10)
            }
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
        .sheet(isPresented: $showDelete) {
            if let row = deletionTarget, let session = row.deletionSession, model.activeChatId == chat.id,
               model.activeChatMessages.contains(where: { $0.id == row.id && $0.chatId == chat.id && $0.deletionSession == session }) {
                AndroidDeletion(chat: chat.id, message: row.id, session: session, presented: $showDelete).id(row.id)
            } else {
                Text("Message unavailable")
            }
        }
        .sheet(isPresented: $showReactions) {
            if let id = reactionID, model.activeChatId == chat.id,
               model.activeChatMessages.contains(where: { $0.id == id && $0.chatId == chat.id }) {
                AndroidReactions(chat: chat.id, message: id, presented: $showReactions).id(id)
            } else {
                Text("Message unavailable")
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
                if active && model.loadingNote {
                    ProgressView()
                    Text("Cancel loading")
                } else {
                    Image(systemName: active ? "xmark" : "play.fill")
                    Text(active ? "Stop" : "Play voice note")
                }
                Text(String(format: "%d:%02d", seconds / 60, seconds % 60))
            }
        }
        .buttonStyle(.plain)
        .disabled(model.callActive || model.recordingChat != nil)
    }

    private func sendText(_ submitted: String, fromDraft: Bool) {
        guard !sendingText else { return }
        let destination = chat.id
        let target = replyID
        sendingText = true
        model.sendTelegramMessage(submitted, to: destination, replyingTo: target) { accepted in
            Task { @MainActor in
                sendingText = false
                guard accepted && model.activeChatId == destination else { return }
                if replyID == target { replyID = nil }
                if fromDraft && draft == submitted { draft = "" }
            }
        }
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
                if replyID == nil && chat.canSendPhotos == true {
                    Button {
                        PlatformTelegram.choosePhoto(chat, caption: draft) { accepted in
                            Task { @MainActor in
                                if model.activeChatId == chat.id && draft == accepted { draft = "" }
                            }
                        }
                    } label: {
                        Text("Photo").frame(minHeight: 44)
                    }.disabled(sendingText).accessibilityLabel("Send photo")
                }
                Menu {
                    ForEach(TelegramInlineButton.quickReplies, id: \.self) { reply in
                        Button(reply) { sendText(reply, fromDraft: false) }
                    }
                } label: {
                    Text("⚡").font(.title3).frame(width: 40, height: 44)
                }.disabled(sendingText).accessibilityLabel("Quick replies")
                TextField(linkedAgent == nil ? "Message" : "Telegram message", text: $draft)
                    .textFieldStyle(.roundedBorder)
                if replyID == nil && draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button { model.recordNote(chat: chat.id) } label: {
                        Text("Record").frame(minHeight: 44)
                    }
                    .disabled(model.callActive)
                    .accessibilityLabel("Record voice note")
                } else {
                    Button {
                        sendText(draft, fromDraft: true)
                    } label: {
                        Image(systemName: "paperplane.fill").font(.title2).frame(width: 44, height: 44)
                    }
                    .disabled(sendingText || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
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

struct SpoilerPhoto: View {
    let fileID: Int
    @State var revealed = false
    var body: some View {
        if revealed {
            TelegramPhoto(fileID: fileID)
        } else {
            Button("Reveal photo") { revealed = true }
        }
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
    let original: TelegramChatRow
    var chat: TelegramChatRow { model.telegramChats.first { $0.id == original.id } ?? original }
    init(chat: TelegramChatRow, presented: Binding<Bool>) {
        original = chat
        _presented = presented
    }
    @Binding var presented: Bool
    @State var model = AppViewModel.shared

    var body: some View {
        NavigationStack {
            Form {
                NavigationLink("Search messages") { TelegramMessageSearch(chat: chat.id) }
                Section("Privacy") { TelegramPrivacyControls(chat: chat) }
                if !chat.secret && chat.identity.filterReason == nil {
                    Section("Inbox link") { InboxLinkOptions(chat: chat) }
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
                            VoiceLinkOptions(chat: chat, presented: $presented)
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
                } else if !chat.secret {
                    Section("Filtered chat") {
                        Text("Voice linking, autoplay and agent commands are unavailable for filtered chats.")
                        if model.assistantChatIds.contains(chat.id) {
                            Button("Remove Agent Label") { model.toggleAssistantChat(chat.id) }
                        }
                        if model.autoplayChats.contains(chat.id) {
                            Button("Turn off autoplay") { model.setAutoplay(false, chat: chat.id) }
                        }
                    }
                }
            }
            .navigationTitle("Chat settings")
            .toolbar { ToolbarItem(placement: .automatic) { Button("Done") { presented = false } } }
        }
    }
}

struct VoiceLinkOptions: View {
    let chat: TelegramChatRow
    @Binding var presented: Bool
    @State var model = AppViewModel.shared
    @State var agent = ""

    var body: some View {
        Group {
            Button("Match chat name") { agent = "" }
            if !model.inboxAgents.isEmpty {
                ForEach(model.inboxAgents) { item in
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
            } else if model.inboxAgents.isEmpty {
                Text("Connect OpenClaw to link an agent.").font(.caption)
            }
            ForEach(model.inboxAgents) { agent in
                if agent.id != current && model.inbox.linkedChat(agent.id, gateway: gateway) == nil {
                    Button("Link " + agent.name) { model.setInboxLink(chat: chat.id, agent: agent.id) }
                }
            }
            Text("One inbox entry with separate histories. Talk uses the linked agent. Device access stays unchanged.").font(.caption)
        }
        .disabled(model.callActive)
    }
}

struct TelegramMessageSearch: View {
    @State var search: TelegramSearch
    @State var text = ""
    @State var model = AppViewModel.shared

    init(chat: Int64) {
        _search = State(initialValue: TelegramSearch(chat: chat) { id, query, cursor in
            #if os(Android)
            let json: String = await withCheckedContinuation { continuation in
                AndroidPlatform.shared.tdlibSearch(chat: id, query: query, cursor: cursor) {
                    continuation.resume(returning: $0)
                }
            }
            return try JSONDecoder().decode(TelegramSearch.Page.self, from: Data(json.utf8))
            #else
            throw CancellationError()
            #endif
        })
    }

    var body: some View {
        VStack {
            TextField("Search messages", text: $text)
                .textFieldStyle(.roundedBorder).padding(.horizontal)
                .onChange(of: text) { _, value in search.search(value) }
            List {
                let visible = search.results.filter { !model.deletedMessageIDs.contains($0.id) }
                ForEach(visible) { result in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: result.sender).font(.caption.bold())
                        Text(Date(timeIntervalSince1970: TimeInterval(result.date)).formatted(date: .abbreviated, time: .shortened))
                            .font(.caption2).foregroundStyle(.secondary)
                        Text(verbatim: result.preview).lineLimit(4)
                    }
                }
                if search.loading {
                    ProgressView()
                } else if search.failed {
                    Button("Retry search") { search.more() }
                } else if !search.query.isEmpty {
                    if visible.isEmpty {
                        Text(search.hasMore ? "No visible matches yet" : "No visible matches")
                    }
                    if search.hasMore { Button("Search older messages") { search.more() } }
                }
            }
        }
        .navigationTitle("Search")
        .onAppear { model.activeSearch = search }
        .onDisappear { search.clear() }
    }
}

struct AndroidReactions: View {
    @State var picker: TelegramReactionPicker
    @Binding var presented: Bool

    init(chat: Int64, message: Int64, presented: Binding<Bool>) {
        _picker = State(initialValue: TelegramReactionPicker(chat: chat, message: message))
        _presented = presented
    }

    private func request(_ chat: Int64, _ message: Int64, _ emoji: String, _ remove: Bool) async throws -> String {
        #if os(Android)
        let response: String = await withCheckedContinuation { callback in
            AndroidPlatform.shared.tdlibReactions(chat: chat, message: message, emoji: emoji, remove: remove) {
                callback.resume(returning: $0)
            }
        }
        guard !response.isEmpty else { throw CancellationError() }
        return response
        #else
        throw CancellationError()
        #endif
    }

    private func load() async {
        await picker.load { chat, message in
            struct Options: Decodable {
                let current: [TelegramReaction]
                let allowed: [String]
            }
            let data = try await request(chat, message, "", false)
            let options = try JSONDecoder().decode(Options.self, from: Data(data.utf8))
            return TelegramReaction.options(current: options.current, allowed: options.allowed)
        }
    }

    private func choose(_ option: TelegramReaction) {
        Task { @MainActor in
            let ok = await picker.choose(option) { chat, message, emoji, remove in
                guard try await request(chat, message, emoji, remove) == "ok" else { throw CancellationError() }
            }
            if ok { presented = false }
        }
    }

    private func choiceRow(_ index: Int) -> some View {
        let items: [TelegramReaction] = Array(picker.choices.dropFirst(index * 4).prefix(4))
        return HStack {
            ForEach(items, id: \.emoji) { option in
                choiceButton(option)
            }
        }
    }

    private func choiceButton(_ option: TelegramReaction) -> some View {
        let title = (option.chosen ? "Remove " : "React with ") + option.emoji
        return Button { choose(option) } label: {
            Text(verbatim: option.label).font(.title3).frame(minWidth: 52, minHeight: 44)
        }
        .accessibilityLabel(Text(verbatim: title))
        .disabled(picker.busy)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    if picker.busy {
                        ProgressView()
                    } else if let error = picker.error {
                        Text(error)
                        Button("Reload") { Task { await load() } }
                    } else if picker.choices.isEmpty {
                        Text("No emoji reactions available")
                    }
                    ForEach(Array(0..<((picker.choices.count + 3) / 4)), id: \.self) { index in
                        choiceRow(index)
                    }
                }.padding()
            }
            .navigationTitle("Reactions")
            .toolbar { ToolbarItem(placement: .automatic) { Button("Done") { presented = false } } }
            .task { await load() }
        }
    }
}

struct AndroidDeletion: View {
    @State var flow: TelegramDeletion
    let session: Int64
    @Binding var presented: Bool

    init(chat: Int64, message: Int64, session: Int64, presented: Binding<Bool>) {
        _flow = State(initialValue: TelegramDeletion(chat: chat, message: message))
        self.session = session
        _presented = presented
    }

    private func request(_ chat: Int64, _ message: Int64, _ action: String) async throws -> String {
        #if os(Android)
        let response: String = await withCheckedContinuation { callback in
            AndroidPlatform.shared.tdlibDeletion(chat: chat, message: message, expected: session, action: action) {
                callback.resume(returning: $0)
            }
        }
        guard !response.isEmpty else { throw CancellationError() }
        return response
        #else
        throw CancellationError()
        #endif
    }

    private func permissions(_ chat: Int64, _ message: Int64) async throws -> TelegramDeletionRights {
        let data = try await request(chat, message, "permissions")
        return try JSONDecoder().decode(TelegramDeletionRights.self, from: Data(data.utf8))
    }

    private func confirm(_ revoke: Bool) {
        Task {
            let ok = await flow.confirm(revoke: revoke, fetch: permissions) { chat, message, everyone in
                guard try await request(chat, message, everyone ? "everyone" : "local") == "ok" else {
                    throw CancellationError()
                }
            }
            if ok { presented = false }
        }
    }

    var body: some View {
        List {
            Text("Delete this message?").font(.headline)
            if flow.busy { ProgressView() }
            if let error = flow.error {
                Text(error)
                Button("Retry permissions") { Task { await flow.load(permissions) } }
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
            Button("Cancel") { presented = false }
        }
        .disabled(flow.busy)
        .task { await flow.load(permissions) }
    }
}
