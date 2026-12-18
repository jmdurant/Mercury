import SwiftUI
import AgentCore

struct ContentView: View {
    @State var model = AppViewModel.shared

    init() {}

    var body: some View {
        let pending = model.pendingAction
        Group {
            if model.isWatch { WearHome() }
            else { phoneTabs }
        }
        .sheet(isPresented: Binding(
            get: { model.pendingAction != nil },
            set: { shown in
                if !shown, let pending { model.actionReview.answer(pending.id, allow: false) }
            }
        )) {
            if let request = model.pendingAction {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text(request.source).font(.caption).foregroundStyle(.secondary)
                        Text(request.action.kind.label + "?").font(.headline)
                        Text(request.action.detail)
                        Button("Allow once") { model.actionReview.answer(request.id, allow: true) }
                            .buttonStyle(.borderedProminent)
                        Button("Decline") { model.actionReview.answer(request.id, allow: false) }
                            .buttonStyle(.bordered)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(model.isWatch ? 29 : 16)
                }
                .onDisappear { model.actionReview.answer(request.id, allow: false) }
            }
        }
    }
    private var phoneTabs: some View {
        TabView(selection: $model.selectedTab) {
            GatewayTab().tag("node").tabItem { Label("OpenClaw", systemImage: "house") }
            TelegramChatsTab().tag("chats").tabItem { Label("Telegram", systemImage: "paperplane") }
            VoiceTab().tag("voice").tabItem { Label("Voice", systemImage: "phone") }
            SettingsTab().tag("settings").tabItem { Label("Settings", systemImage: "gearshape") }
        }
    }
}

struct VoiceTab: View {
    @State var model = AppViewModel.shared

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    Circle()
                        .fill(voiceOrbColor)
                        .frame(width: 112, height: 112)
                        .overlay(
                            Image(systemName: "phone.fill")
                                .font(.system(size: 40))
                                .foregroundStyle(.white)
                        )
                        .padding(.top, 12)

                    Text(voiceStatusText)
                        .font(.headline)
                        .foregroundStyle(model.voiceState == .error ? .red : .secondary)
                        .multilineTextAlignment(.center)

                    if !model.activeVoiceModel.isEmpty {
                        Text(model.activeVoiceModel)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let notice = model.voiceNotice {
                        Text(notice)
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .multilineTextAlignment(.center)
                    }

                    Button {
                        model.toggleVoice()
                    } label: {
                        Label(
                            model.voiceState == .live || model.voiceState == .connecting ? "End" : "Talk",
                            systemImage: model.voiceState == .live || model.voiceState == .connecting ? "xmark" : "phone.fill"
                        )
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(model.voiceState == .live ? .red : .blue)

                    if !model.userTranscript.isEmpty || !model.assistantTranscript.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            if !model.userTranscript.isEmpty {
                                Text("You: \(model.userTranscript)")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            }
                            if !model.assistantTranscript.isEmpty {
                                Text(model.assistantTranscript)
                                    .font(.callout)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                        .background(Color.secondary.opacity(0.12))
                        .cornerRadius(12)
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        Picker("Voice service", selection: $model.voiceBackend) {
                            ForEach(VoiceBackend.allCases) { backend in
                                Text(backend.label).tag(backend)
                            }
                        }
                        .disabled(model.voiceState == .live || model.voiceState == .connecting)

                        if model.voiceBackend == .openClaw {
                            Picker("Model", selection: $model.talkModel) {
                                ForEach(TalkModel.allCases) { m in
                                    Text(m.label).tag(m)
                                }
                            }
                            .disabled(model.voiceState == .live || model.voiceState == .connecting)

                            Text(model.talkModel.explanation)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        if !model.agents.isEmpty {
                            Picker("Agent", selection: $model.defaultAgentId) {
                                Text("Gateway default").tag("")
                                ForEach(model.agents) { agent in
                                    Text(agent.name).tag(agent.id)
                                }
                            }
                            .disabled(model.voiceState == .live || model.voiceState == .connecting)
                        } else {
                            TextField("Agent ID (optional)", text: $model.defaultAgentId)
                                .textFieldStyle(.roundedBorder)
                                .disabled(model.voiceState == .live || model.voiceState == .connecting)
                        }
                    }
                    .padding()
                    .background(Color.secondary.opacity(0.08))
                    .cornerRadius(12)
                }
                .padding()
            }
            .navigationTitle("Live Voice")
        }
    }

    private var voiceOrbColor: Color {
        switch model.voiceState {
        case .idle: return .gray
        case .connecting: return .orange
        case .live: return model.isAgentSpeaking ? .blue : .green
        case .error: return .red
        }
    }

    private var voiceStatusText: String {
        switch model.voiceState {
        case .idle: return "Ready to talk"
        case .connecting: return "Connecting…"
        case .live: return model.isAgentSpeaking ? "Agent speaking…" : "Listening"
        case .error: return model.voiceLastError ?? "Voice failed. Tap Talk to retry."
        }
    }

}

struct GatewayTab: View {
    @State var model = AppViewModel.shared
    @State var pasteCode = ""

    private var pairing: some View {
        Section("Pair with Setup QR or Code") {
            Button {
                model.scanSetupQR()
            } label: {
                Label("Scan Setup QR", systemImage: "camera.viewfinder")
            }
            Text("Run `openclaw qr` on your gateway and scan the code here.").font(.caption)
            SecureField("Or paste setup code", text: $pasteCode)
            Button("Apply Setup Code") {
                if model.applySetupCode(pasteCode) {
                    pasteCode = ""
                }
            }
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if model.nodeStatus == .connected {
                    Section("Agents") {
                        if model.agents.isEmpty {
                            NavigationLink("Gateway agent") {
                                GatewayChatScreen(agentID: model.agentsDefaultId, title: "Agent")
                            }
                        }
                        ForEach(model.agents) { agent in
                            NavigationLink(agent.name) {
                                GatewayChatScreen(agentID: agent.id, title: agent.name)
                            }
                        }
                    }
                }
                if model.gatewayURL.isEmpty && model.remoteURL.isEmpty { pairing }
                Section("OpenClaw Node") {
                    HStack {
                        Text("Status")
                        Spacer()
                        Text(model.nodeStatus.rawValue.capitalized)
                            .foregroundStyle(nodeStatusColor)
                            .fontWeight(.semibold)
                    }
                    if !model.nodeLastEvent.isEmpty {
                        Text(model.nodeLastEvent)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Button(
                        model.nodeStatus == .connected || model.nodeStatus == .connecting || model.nodeStatus == .pending
                            ? "Disconnect Node" : "Connect as Node"
                    ) {
                        if model.nodeStatus == .idle || model.nodeStatus == .error {
                            model.startNode()
                        } else {
                            model.stopNode()
                        }
                    }
                    .disabled(model.gatewayURL.isEmpty && model.remoteURL.isEmpty)
                }

                if !model.gatewayURL.isEmpty || !model.remoteURL.isEmpty { pairing }
                NavigationLink("Manual connection") { GatewayEditor() }
                Section("Local Network Discovery") {
                    Button(model.isDiscovering ? "Stop Searching" : "Find Gateway on Wi-Fi") {
                        model.toggleDiscovery()
                    }
                    ForEach(model.discoveredGateways) { gw in
                        NavigationLink {
                            GatewayEditor(discovered: gw.url)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(gw.name).font(.subheadline)
                                Text(gw.url).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                Section("Recent Agent Activity") {
                    if model.auditLog.isEmpty {
                        Text("No activity yet").foregroundStyle(.secondary)
                    } else {
                        ForEach(Array(model.auditLog.prefix(30).enumerated()), id: \.offset) { _, entry in
                            Text(entry).font(.caption)
                        }
                        Button("Clear Log", role: .destructive) {
                            model.clearAuditLog()
                        }
                    }
                }
            }
            .navigationTitle("AgentOnDemand")
        }
    }

    private var nodeStatusColor: Color {
        switch model.nodeStatus {
        case .idle: return .secondary
        case .connecting, .pending: return .orange
        case .connected: return .green
        case .error: return .red
        }
    }

}

struct SettingsTab: View {
    @State var model = AppViewModel.shared
    @State var showResetConfirm = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Agent May Access") {
                    ForEach(AgentConsent.allCases) { consent in
                        Toggle(consent.label, isOn: Binding(
                            get: { model.isConsented(consent) },
                            set: { model.setConsent(consent, $0) }
                        ))
                    }
                }

                Section("App actions") {
                    ForEach(DeviceAction.Kind.android) { kind in
                        Picker(kind.label, selection: Binding(
                            get: { model.actionMode(kind) },
                            set: { model.setActionMode($0, for: kind) }
                        )) {
                            ForEach(DeviceAction.Mode.allCases) { mode in
                                Text(mode.label).tag(mode)
                            }
                        }
                    }
                    Text("Automatic actions run without asking. Enable Actions above. Directions also require Location and reminders require Calendar.")
                        .font(.caption)
                    NavigationLink("Local reminders") { AndroidRemindersView() }
                    if model.actionMode(.launchApp) != .disabled {
                        Button(model.allowedPackage.isEmpty ? "Choose allowed app" : "Change allowed app") { model.chooseApp() }
                        Text(model.allowedPackage.isEmpty ? "OpenClaw can only launch an app you select." : "Allowed package: " + model.allowedPackage)
                            .font(.caption)
                    }
                }

                Section("Weather") {
                    Toggle("Allow weather forecasts", isOn: $model.allowForecast)
                    Text("Sends your location rounded to 0.1° to MET Norway (api.met.no) when an agent requests weather. Requires Location.")
                        .font(.caption)
                }

                Section("Gateway Connection") {
                    NavigationLink("Gateway setup") { GatewayEditor() }
                    TextField("Device Name", text: $model.deviceName)
                    Toggle("Auto-connect on launch", isOn: $model.isAutoConnect)
                }

                Section("Voice Options") {
                    Toggle("Auto-stop when quiet", isOn: $model.autoStopOnSilence)
                    if model.autoStopOnSilence {
                        HStack {
                            Slider(value: $model.silenceTimeout, in: 3...30, step: 1)
                            Text("\(Int(model.silenceTimeout))s")
                        }
                    }
                    if model.voiceBackend == .custom {
                        TextField("Custom Voice Endpoint", text: $model.customVoiceEndpoint)
                        TextField("Remote Custom Voice Endpoint", text: $model.customRemoteVoiceEndpoint)
                        SecureField("Custom Voice Token", text: $model.customVoiceToken)
                    } else {
                        Button("Re-pair Voice Access") {
                            model.resetVoiceAccess()
                        }
                    }
                }

                Section("Telegram (TDLib)") {
                    HStack {
                        Text("Status")
                        Spacer()
                        Text(model.telegramAuthState.rawValue)
                            .foregroundStyle(.secondary)
                    }
                    SecureField("Telegram #command token (optional)", text: $model.commandToken)
                    Toggle("Answer natural questions", isOn: $model.naturalQuestions)
                        .disabled(!model.commandToken.isEmpty)
                    Text("Recognizes short questions in chats marked as agents, such as “How many steps today?” A command token restricts replies to tagged commands.")
                        .font(.caption)
                    TextField("API ID override (optional)", text: $model.telegramApiIdOverride)
                    SecureField("API Hash override (optional)", text: $model.telegramApiHashOverride)
                    if model.telegramAuthState == .ready {
                        Button("Log Out of Telegram", role: .destructive) {
                            model.logOutTelegram()
                        }
                    } else {
                        Button("Reconnect Telegram") {
                            model.startTelegram()
                        }
                    }
                }

                #if os(Android)
                Section("Health Connect") {
                    Button("Review health access") { AndroidPlatform.shared.showHealthAccess() }
                    Text("Choose which records Android can share with this app. Agent consent is managed separately.").font(.caption)
                }
                #endif
                Section("Android Permissions & Reset") {
                    Button("Grant Mic / Location / Calendar / Notifications") {
                        model.requestPermissions()
                    }
                    Button("Reset OpenClaw Setup", role: .destructive) {
                        showResetConfirm = true
                    }
                }
            }
            .navigationTitle("Settings")
            .confirmationDialog("Reset OpenClaw Setup?", isPresented: $showResetConfirm) {
                Button("Reset Everything", role: .destructive) { model.resetSetup() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Clears gateway URLs, encrypted tokens, and this device’s Ed25519 identity.")
            }
        }
    }
}

struct GatewayEditor: View {
    @Environment(\.dismiss) var dismiss
    private let model = AppViewModel.shared
    var discovered: String? = nil
    @State var primary = ""
    @State var remote = ""
    @State var token = ""
    @State var clientID = ""
    @State var secret = ""
    @State var invalid = false

    var body: some View {
        Form {
            Section("Gateway") {
                TextField("Gateway URL", text: $primary)
                TextField("Remote wss:// URL", text: $remote)
                SecureField("Gateway token", text: $token)
            }
            Section("Cloudflare Access (optional)") {
                TextField("Client ID", text: $clientID)
                SecureField("Client secret", text: $secret)
            }
            if invalid {
                Text("Check gateway URLs and enter both Cloudflare fields or leave both empty.").foregroundStyle(.red)
            }
            Button("Save and connect") {
                if model.configureGateway(primary: primary, remote: remote, token: token, clientID: clientID, secret: secret) {
                    dismiss()
                } else { invalid = true }
            }
        }
        .navigationTitle("Gateway setup")
        .onAppear {
            primary = discovered ?? model.gatewayURL
            if primary == model.gatewayURL {
                remote = model.remoteURL
                token = model.gatewayToken
                clientID = model.cfClientId
                secret = model.cfClientSecret
            }
        }
        .onChange(of: primary) { old, value in
            if old == model.gatewayURL && value != old && remote == model.remoteURL { remote = "" }
            clearIfChanged()
        }
        .onChange(of: remote) { _, _ in clearIfChanged() }
    }

    private func clearIfChanged() {
        if primary != model.gatewayURL || remote != model.remoteURL {
            token = ""
            clientID = ""
            secret = ""
        }
    }
}

/// The visible conversation owns its call. A Telegram link supplies only the
/// agent ID. Its message history and voice notes stay in Telegram.
struct AgentVoiceControls: View {
    let agentID: String
    var linkedName: String? = nil
    @State var model = AppViewModel.shared
    @State var pressing = false

    private var mine: Bool { model.conversationAgentID == agentID }
    private var active: Bool { mine && model.callActive }
    private var handsFree: Bool { active && !model.inputMode.pushToTalk }
    private var status: String {
        if model.voiceState == .connecting { return "Connecting…" }
        if model.isAgentSpeaking { return "Speaking" }
        switch model.inputMode {
        case .held: return "Mic on"
        case .released: return "Mic off"
        case .handsFree: return "Listening"
        case .muted: return "Muted"
        }
    }

    var body: some View {
        VStack(spacing: 6) {
            if let linkedName {
                Text("Telegram text · Voice with " + linkedName).font(.caption)
            }
            if model.callActive && !mine {
                Button("End other voice session") { model.stopVoice() }
            } else {
                // Keep the gesture in the same Compose slot as the call changes
                // state and captions appear, including the initial connection.
                VStack(spacing: 4) {
                    if mine, let error = model.voiceLastError {
                        Text(error).font(.caption).foregroundStyle(.red)
                    }
                    if active {
                        HStack {
                            Text(status).font(.caption)
                            Spacer()
                            Button("End") { model.stopVoice() }.tint(.red)
                        }
                        if let notice = model.voiceNotice { Text(notice).font(.caption) }
                        if !model.userTranscript.isEmpty { Text(model.userTranscript).lineLimit(2).font(.caption) }
                        if !model.assistantTranscript.isEmpty { Text(model.assistantTranscript).lineLimit(3) }
                    }
                }
                HStack(spacing: 12) {
                    if handsFree {
                        Button(model.inputMode == .muted ? "Unmute" : "Mute") { model.toggleMute() }
                            .disabled(model.voiceState != .live)
                            .buttonStyle(.bordered)
                    } else {
                        Button("Talk") { model.beginConversation(agentID: agentID, holding: false) }
                            .buttonStyle(.borderedProminent)
                            .disabled(pressing)
                        Text(pressing ? (model.voiceState == .connecting ? "Keep holding…" : "Release to finish") : "Hold to talk")
                            .font(.headline)
                            .frame(maxWidth: .infinity, minHeight: 48)
                            .background(pressing ? Color.red.opacity(0.22) : Color.blue.opacity(0.16))
                            .cornerRadius(24)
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
                    }
                }
            }
        }
        .padding(.horizontal)
        .onDisappear {
            pressing = false
            if mine { model.stopVoice() }
        }
    }
}

struct GatewayChatScreen: View {
    let agentID: String
    let title: String
    private let model = AppViewModel.shared
    private var chat: AppViewModel.ChatState { model.chatState }
    @State var draft = ""

    var body: some View {
        VStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 10) {
                        ForEach(chat.messages) { message in
                            Text(message.text)
                                .padding(10)
                                .background(message.isUser ? Color.blue.opacity(0.2) : Color.secondary.opacity(0.14))
                                .cornerRadius(12)
                                .frame(maxWidth: .infinity, alignment: message.isUser ? .trailing : .leading)
                        }
                        if !chat.reply.isEmpty { Text(chat.reply) }
                        else if chat.waiting { ProgressView() }
                        if let error = chat.error {
                            Text(error)
                            Button("Reconnect") { model.openChat(agentID: agentID) }
                        } else if !chat.ready { ProgressView() }
                        else if chat.messages.isEmpty { Text("Start a conversation with \(title).") }
                        Color.clear.frame(height: 1).id("end")
                    }.padding()
                }
                .onChange(of: chat.messages.count) { _, _ in proxy.scrollTo("end", anchor: .bottom) }
                .onChange(of: chat.reply) { _, _ in proxy.scrollTo("end", anchor: .bottom) }
            }
            AgentVoiceControls(agentID: agentID)
            HStack {
                TextField("Message", text: $draft)
                Button("Send") { if model.chat.send(draft) { draft = "" } }
                    .disabled(!chat.ready || chat.waiting || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }.padding()
        }
        .navigationTitle(title)
        .toolbar { ToolbarItem(placement: .automatic) { GatewayPrivacyControl() } }
        .onAppear { model.openChat(agentID: agentID) }
        .onDisappear { model.chat.close() }
        .onChange(of: model.conversationAgentID) { previous, next in
            if previous == agentID && next == nil { model.chat.refreshAfterVoice(agentID: agentID) }
        }
        .onChange(of: chat.failedDraft) { _, text in if let text, draft.isEmpty { draft = text } }
        .onChange(of: model.nodeStatus) { _, status in
            if status == .connected { model.openChat(agentID: agentID) }
        }
    }
}

struct AndroidRemindersView: View {
    @State var model = AppViewModel.shared
    var body: some View {
        List {
            Text("Saved on this device by your agents. These reminders have no scheduled alarm.").font(.caption)
            if model.reminders.isEmpty { Text("No pending reminders") }
            ForEach(Array(model.reminders.indices), id: \.self) { index in
                if model.reminders.indices.contains(index) {
                    HStack {
                        Text(model.reminders[index])
                        Spacer()
                        Button("Done") {
                            if model.reminders.indices.contains(index) { model.reminders.remove(at: index) }
                        }
                    }
                }
            }
        }
        .navigationTitle("Local reminders")
    }
}

struct GatewayPrivacyControl: View {
    @State var model = AppViewModel.shared
    @State var show = false
    @State var unavailable = false

    var body: some View {
        Button("Saved chat") { show = true }
            .alert("Chat privacy", isPresented: $show) {
                if let url = model.controlURL {
                    Button("Open Control UI") { unavailable = !PlatformSensors.openExternalURL(url.absoluteString) }
                }
                Button("Close", role: .cancel) {}
            } message: { Text(ChatPrivacy.gatewayNotice) }
            .alert("Open your gateway in a browser.", isPresented: $unavailable) {
                Button("OK") {}
            }
    }
}
