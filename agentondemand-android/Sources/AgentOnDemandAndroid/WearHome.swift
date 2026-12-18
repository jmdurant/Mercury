import SwiftUI
import AgentCore

/// Runs on the watch's own OpenClaw node, Telegram session and credentials.
/// Keep controls in a single scroll column so they clear the circular bezel.
struct WearColumn<Content: View>: View {
    let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }

    var body: some View {
        ScrollView {
            VStack(spacing: 8) { content }
                .frame(maxWidth: .infinity)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
                .padding(.vertical, 36)
        }
        .toolbar(.hidden, for: .navigationBar)
    }
}

struct WearHome: View {
    @State var model = AppViewModel.shared
    @State var selectedChat: TelegramChatRow?
    @State var showFiltered = false

    @ViewBuilder private func group(_ title: String, _ agents: [OpenClawAgent], _ rows: [TelegramChatRow]) -> some View {
        if !agents.isEmpty || !rows.isEmpty {
            Text(title).font(.caption).foregroundStyle(.secondary)
            ForEach(agents) { agent in
                NavigationLink(agent.name) {
                    WearAgent(agentID: agent.id, title: agent.name)
                }.buttonStyle(.borderedProminent)
            }
            ForEach(rows) { row in
                let suffix = model.groupedAgent(row).map { "\n+ " + $0.name } ?? ""
                NavigationLink(row.displayTitle + suffix) { WearTelegramChat(chat: row) }.buttonStyle(.bordered)
            }
        }
    }

    var body: some View {
        NavigationStack {
            WearColumn {
                Text("Chats").font(.headline)
                if !model.hasGateway && model.telegramAuthState != .ready {
                    NavigationLink("Gateway setup") { WearSetup() }.buttonStyle(.borderedProminent)
                    NavigationLink("Connect Telegram") { WearTelegram() }.buttonStyle(.bordered)
                } else if model.hasGateway && model.nodeStatus != .connected {
                    if model.nodeStatus == .idle || model.nodeStatus == .error {
                        Button("Reconnect") { model.startNode() }.buttonStyle(.borderedProminent)
                    }
                    Text(model.nodeStatus.rawValue.capitalized).font(.caption)
                    if !model.nodeLastEvent.isEmpty { Text(model.nodeLastEvent).font(.caption) }
                }
                let rows = model.visibleTelegramChats
                let agents = model.standaloneAgents
                group("Pinned", agents.filter { model.pinned($0) }, rows.filter { model.pinned($0) })
                group("Agents", agents.filter { !model.pinned($0) },
                      rows.filter { !model.pinned($0) && model.isAgentRow($0) })
                group("Chats", [], rows.filter { !model.pinned($0) && !model.isAgentRow($0) })
                if !model.filteredTelegramChats.isEmpty {
                    Button(showFiltered ? "Hide filtered chats" : "Filtered chats (\(model.filteredTelegramChats.count))") {
                        showFiltered.toggle()
                    }
                    if showFiltered {
                        ForEach(model.filteredTelegramChats) { row in
                            NavigationLink(row.displayTitle + "\n" + (row.identity.filterReason ?? "")) {
                                WearTelegramChat(chat: row)
                            }.buttonStyle(.bordered)
                        }
                    }
                }
                NavigationLink("Settings") { WearSettings() }.buttonStyle(.bordered)
            }
            .navigationDestination(item: $selectedChat) { chat in WearTelegramChat(chat: chat) }
            .onChange(of: model.telegramPath) { _, path in
                if let chat = path.last {
                    selectedChat = chat
                    model.telegramPath = []
                }
            }
        }
    }
}

struct WearSetup: View {
    @Environment(\.dismiss) var dismiss
    @State var model = AppViewModel.shared
    @State var code = ""
    @State var url = ""
    @State var token = ""
    @State var error = ""

    var body: some View {
        WearColumn {
            Text("Gateway setup").font(.headline)
            SecureField("Setup code", text: $code).textFieldStyle(.roundedBorder)
            Button("Apply code") {
                if model.applySetupCode(code) { code = ""; dismiss() }
                else { error = model.nodeLastEvent }
            }.buttonStyle(.borderedProminent)
            if !error.isEmpty { Text(error).font(.caption) }
            Button(model.isDiscovering ? "Stop search" : "Find on Wi-Fi") { model.toggleDiscovery() }
            ForEach(model.discoveredGateways) { gateway in
                Button(gateway.name) { url = gateway.url; token = "" }
            }
            TextField("Gateway URL", text: $url).textFieldStyle(.roundedBorder)
                .autocorrectionDisabled().textInputAutocapitalization(.never)
            SecureField("Gateway token", text: $token).textFieldStyle(.roundedBorder)
            Button("Save & connect") {
                if model.configureGateway(primary: url, remote: "", token: token, clientID: "", secret: "") {
                    dismiss()
                } else { error = "Check the gateway address." }
            }.buttonStyle(.bordered)
            if model.nodeStatus != .idle { Button("Disconnect") { model.stopNode(); dismiss() } }
            Button("Back") { dismiss() }
        }
        .onAppear { url = model.gatewayURL }
        .onDisappear { if model.isDiscovering { model.toggleDiscovery() } }
    }
}

struct WearAgent: View {
    let agentID: String
    let title: String
    @State var model = AppViewModel.shared
    @State var pressing = false
    @State var typing = false
    @State var draft = ""

    private var mine: Bool { model.conversationAgentID == agentID }

    var body: some View {
        WearColumn {
            Text(title).font(.headline)
            if typing { chat } else { voice }
            Button(typing ? "Voice" : "Chat") { typing.toggle() }
            Button(model.inbox.isPinned(agentID, gateway: model.voiceGatewayIdentity) ? "Unpin" : "Pin") {
                model.toggleAgentPin(agentID)
            }
        }
        .onAppear { model.openChat(agentID: agentID) }
        .onDisappear {
            if mine { model.stopVoice() }
            model.chat.close()
        }
        .onChange(of: model.conversationAgentID) { previous, next in
            if previous == agentID && next == nil { model.chat.refreshAfterVoice(agentID: agentID) }
        }
        .onChange(of: model.chatState.failedDraft) { _, text in
            if let text, draft.isEmpty { draft = text }
        }
    }

    @ViewBuilder private var voice: some View {
        if model.callActive && !mine {
            Button("End other call") { model.stopVoice() }
        } else {
            if !model.callActive || model.inputMode.pushToTalk {
                Button("Talk") { model.beginConversation(agentID: agentID, holding: false) }
                    .buttonStyle(.borderedProminent).disabled(pressing)
                Text(pressing ? "Release to finish" : "Hold to talk")
                    .font(.subheadline.bold())
                    .frame(maxWidth: .infinity, minHeight: 46)
                    .background(pressing ? Color.red.opacity(0.4) : Color.blue.opacity(0.32))
                    .cornerRadius(23)
                    .simultaneousGesture(DragGesture(minimumDistance: 0)
                        .onChanged { _ in
                            guard !pressing else { return }
                            pressing = true
                            model.beginConversation(agentID: agentID, holding: true)
                        }
                        .onEnded { _ in
                            pressing = false
                            if mine { model.releaseHold() }
                        })
            } else {
                Button(model.inputMode == .muted ? "Unmute" : "Mute") { model.toggleMute() }
                    .buttonStyle(.borderedProminent)
            }
            if mine && model.callActive {
                Text(model.voiceState == .connecting ? "Connecting…" :
                     model.isAgentSpeaking ? "Speaking" : model.inputMode.captures ? "Listening" : "Mic off")
                    .font(.caption)
                Button("End") { model.stopVoice() }.tint(.red)
                if !model.assistantTranscript.isEmpty { Text(model.assistantTranscript).font(.caption) }
            } else if let error = model.voiceLastError { Text(error).font(.caption) }
        }
    }

    @ViewBuilder private var chat: some View {
        TextField("Message", text: $draft).textFieldStyle(.roundedBorder)
        Button("Send") { if model.chat.send(draft) { draft = "" } }
            .disabled(!model.chatState.ready || model.chatState.waiting || draft.isEmpty)
            .buttonStyle(.borderedProminent)
        if let error = model.chatState.error {
            Text(error).font(.caption)
            Button("Reconnect") { model.openChat(agentID: agentID) }
        }
        if !model.chatState.reply.isEmpty { Text(model.chatState.reply) }
        else if model.chatState.waiting { ProgressView() }
        ForEach(Array(model.chatState.messages.reversed())) { message in
            Text(message.text).font(.caption).padding(7)
                .background(message.isUser ? Color.blue.opacity(0.3) : Color.secondary.opacity(0.14))
                .cornerRadius(12)
        }
        GatewayPrivacyControl()
    }
}

struct WearSettings: View {
    @State var model = AppViewModel.shared
    var body: some View {
        WearColumn {
            Text("Settings").font(.headline)
            NavigationLink("Gateway setup") { WearSetup() }
            NavigationLink("Telegram account") { WearTelegram() }
            Button("Permissions") { model.requestPermissions() }.buttonStyle(.bordered)
            ForEach(AgentConsent.allCases) { category in
                Toggle(category.label, isOn: Binding(
                    get: { model.isConsented(category) },
                    set: { model.setConsent(category, $0) }
                )).font(.caption)
            }
            ForEach(DeviceAction.Kind.android) { kind in
                Text(kind.label).font(.caption)
                Picker(kind.label, selection: Binding(
                    get: { model.actionMode(kind) },
                    set: { model.setActionMode($0, for: kind) }
                )) {
                    ForEach(DeviceAction.Mode.allCases) { mode in Text(mode.label).tag(mode) }
                }.labelsHidden()
            }
            Button("Choose app") { model.chooseApp() }
            Toggle("Answer natural questions", isOn: $model.naturalQuestions)
            Toggle("MET Norway weather", isOn: $model.allowForecast)
            Text("Shares approximate location for forecasts.").font(.caption)
            ForEach(Array(model.reminders.enumerated()), id: \.offset) { index, title in
                Text(title)
                Button("Done") { if model.reminders.indices.contains(index) { model.reminders.remove(at: index) } }
            }
        }
    }
}

struct WearTelegram: View {
    @State var model = AppViewModel.shared
    @Environment(\.dismiss) var dismiss
    @State var entry = ""

    var body: some View {
        WearColumn {
            Text("Telegram").font(.headline)
            switch model.telegramAuthState {
            case .ready:
                Text("Telegram connected").font(.caption)
                Button("Refresh") { model.refreshTelegramChats() }
                Button("Sign out", role: .destructive) { model.logOutTelegram() }
            case .waitPhone, .waitCode, .waitPassword:
                if model.telegramAuthState == .waitPhone {
                    TextField("Phone number", text: $entry).textFieldStyle(.roundedBorder)
                } else {
                    SecureField(model.telegramAuthState == .waitCode ? "Login code" : "Password", text: $entry)
                        .textFieldStyle(.roundedBorder)
                }
                Button("Continue") {
                    switch model.telegramAuthState {
                    case .waitPhone: model.submitTelegramPhone(entry)
                    case .waitCode: model.submitTelegramCode(entry)
                    case .waitPassword: model.submitTelegramPassword(entry)
                    default: break
                    }
                    entry = ""
                }
            case .needsCredentials:
                Text("Telegram API credentials required.").font(.caption)
            default: ProgressView()
            }
            if let error = model.telegramError { Text(error).font(.caption) }
        }
        .onChange(of: model.telegramAuthState) { _, state in
            if state == .ready { dismiss() }
        }
    }
}

struct WearTelegramChat: View {
    let chat: TelegramChatRow
    @State var model = AppViewModel.shared
    @State var draft = ""
    var body: some View {
        WearColumn {
            Text(chat.displayTitle).font(.headline)
            if chat.secret && model.state(for: chat) != "ready" {
                Text(model.state(for: chat) == "closed" ? "Secret Chat closed" : "Waiting for key exchange…")
            } else if model.recordingChat == chat.id {
                Button("Send voice") { model.finishNote(send: true) }.buttonStyle(.borderedProminent)
                if chat.canStartSecret {
                    Button("Send once") { model.finishNote(send: true, once: true) }
                }
                Button("Cancel") { model.finishNote(send: false) }
            } else {
                if let agent = model.voiceAgent(for: chat) {
                    let name = model.groupedAgent(chat)?.name ?? agent
                    NavigationLink("OpenClaw · " + name) {
                        WearAgent(agentID: agent, title: name)
                    }.buttonStyle(.borderedProminent)
                }
                Button("Record note") { model.recordNote(chat: chat.id) }.buttonStyle(.bordered)
                TextField("Message", text: $draft).textFieldStyle(.roundedBorder)
                if !draft.isEmpty {
                    Button("Send") { model.sendTelegramMessage(draft, to: chat.id); draft = "" }
                }
            }
            if let error = model.telegramError { Text(error).font(.caption) }
            NavigationLink("Chat settings") { WearChatSettings(chat: chat) }
            ForEach(Array(model.activeChatMessages.reversed())) { row in
                VStack {
                    if row.kind == "photo", let file = row.fileId { TelegramPhoto(fileID: file) }
                    if row.kind == "voice" {
                        Button(model.playingNote == row.playbackKey ? "Stop" : "Play note") { model.playNote(row) }
                    }
                    if !row.text.isEmpty { Text(row.text).font(.caption) }
                }
                .padding(7)
                .background(row.isOutgoing ? Color.blue.opacity(0.3) : Color.secondary.opacity(0.14))
                .cornerRadius(12)
            }
        }
        .onAppear { model.openTelegramChat(chat.id) }
        .onDisappear { model.closeTelegramChat() }
    }
}

struct WearChatSettings: View {
    let chat: TelegramChatRow
    @Environment(\.dismiss) var dismiss
    @State var model = AppViewModel.shared
    @State var agent = ""

    var body: some View {
        WearColumn {
            Text("Chat settings").font(.headline)
            if chat.identity.filterReason == nil {
                Button(model.pinned(chat) ? "Unpin" : "Pin") { model.toggleInboxPin(chat) }
                if !chat.secret { InboxLinkOptions(chat: chat) }
            }
            TelegramPrivacyControls(chat: chat)
            if !chat.secret {
                Toggle("Autoplay notes", isOn: Binding(
                    get: { model.autoplayChats.contains(chat.id) },
                    set: { model.setAutoplay($0, chat: chat.id) }
                ))
                if model.groupedAgent(chat) == nil {
                    Text("OpenClaw voice").font(.headline)
                    Text("Text and notes stay in Telegram.").font(.caption)
                    Button("Match name") { agent = "" }
                    ForEach(model.agents) { item in
                        Button(item.name) { agent = item.id }
                    }
                    TextField("Agent ID", text: $agent).textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                    Button("Save voice link") {
                        model.linkAgent(agent, to: chat.id)
                        dismiss()
                    }.buttonStyle(.borderedProminent).disabled(model.callActive)
                }
                Text("Allow device commands from everyone in this chat.").font(.caption)
                Toggle("Mark as agent", isOn: Binding(
                    get: { model.assistantChatIds.contains(chat.id) },
                    set: { enabled in
                        if enabled != model.assistantChatIds.contains(chat.id) { model.toggleAssistantChat(chat.id) }
                    }
                ))
            }
        }
        .onAppear { agent = model.linkedAgents[String(chat.id)] ?? "" }
    }
}
