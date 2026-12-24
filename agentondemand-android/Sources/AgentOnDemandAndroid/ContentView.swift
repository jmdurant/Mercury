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
            ChatsTab().tag("chats").tabItem { Label("Chats", systemImage: "message") }
            VoiceTab().tag("voice").tabItem { Label("Talk", systemImage: "phone") }
            SettingsTab().tag("settings").tabItem { Label("Settings", systemImage: "gearshape") }
        }
    }
}

struct VoiceTab: View {
    @State var model = AppViewModel.shared
    @State var selecting = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 8) {
                Button(model.agents.first { $0.id == model.defaultAgentId }?.name ??
                       (model.defaultAgentId.isEmpty ? "Gateway default" : model.defaultAgentId)) {
                    selecting = true
                }
                .buttonStyle(.bordered)
                .disabled(model.callActive)
                if model.voiceBackend == .custom && model.defaultAgentId.isEmpty {
                    Button("Choose an agent to talk") { selecting = true }
                } else {
                    AgentVoiceControls(agentID: model.defaultAgentId).id(model.defaultAgentId)
                }
            }
            .navigationTitle("Talk")
        }
        .sheet(isPresented: $selecting) {
            NavigationStack {
                Form {
                    if !model.agents.isEmpty {
                        Picker("Voice agent", selection: $model.defaultAgentId) {
                            Text("Gateway default").tag("")
                            ForEach(model.agents) { agent in Text(agent.name).tag(agent.id) }
                        }
                    } else {
                        TextField("Agent ID", text: $model.defaultAgentId)
                    }
                }
                .navigationTitle("Voice agent")
                .toolbar { ToolbarItem(placement: .automatic) { Button("Done") { selecting = false } } }
            }
        }
    }
}

/// Present one microphone for the linked agent, without changing the
/// default agent or the Telegram recording destination.
struct OpenTalkButton: View {
    let agentID: String
    let name: String
    @State var presented = false

    var body: some View {
        Button("Talk") { presented = true }
            .accessibilityLabel(Text("Talk to " + name))
            .fullScreenCover(isPresented: $presented) {
                VStack(spacing: 8) {
                    HStack {
                        Button("Close") { presented = false }
                        Spacer()
                        Text(name).font(.headline).lineLimit(1)
                    }.padding(.horizontal)
                    AgentVoiceControls(agentID: agentID)
                }
                .padding(.vertical)
            }
    }
}

struct GatewaySettings: View {
    @Environment(\.dismiss) var dismiss
    var fromInbox = false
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
        List {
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
        .navigationTitle("Gateway setup")
        .onChange(of: model.nodeStatus) { _, status in
            if fromInbox && status == .connected { dismiss() }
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
                Section("Connections") {
                    NavigationLink("Gateway setup") { GatewaySettings() }
                    NavigationLink("Telegram account") { TelegramAccount() }
                }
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

                Section("Location and weather") {
                    Toggle("Look up city for Telegram", isOn: $model.allowCityLookup)
                    Text("On Android 13 or later, Android’s geocoder may receive coordinates rounded to 0.01° for location and status replies. If no city is found, replies use coordinates. Requires Location.")
                        .font(.caption)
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
                        if model.talkModel == .local {
                            Toggle("Filter Live mic", isOn: $model.filterLocalLive)
                                .disabled(model.callActive)
                        }
                    }

                    Toggle("End Live when quiet", isOn: $model.autoStopOnSilence)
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

struct AgentVoiceControls: View {
    let agentID: String
    /// When set, the reply shows as a one-line peek that opens a full transcript elsewhere.
    /// Showing it hides these controls, so the host then ends the session when it leaves.
    var showTranscript: (() -> Void)? = nil
    @State var voice = AppViewModel.shared
    @State var pressedAt: Date?
    @State var cancelling = false

    private var mine: Bool { voice.conversationAgentID == agentID }
    private var active: Bool { mine && voice.callActive }
    private var live: Bool { active && !voice.inputMode.pushToTalk }
    private var recording: Bool { active && voice.inputMode == .held }
    private var sending: Bool { active && (voice.sendWhenReady || voice.turnState.sending) }
    private var speaking: Bool { active && voice.isAgentSpeaking }
    private var muted: Bool { live && voice.inputMode == .muted }
    private var compact: Bool { voice.isWatch }
    private var diameter: CGFloat { compact ? 62 : 160 }
    private var color: Color {
        if cancelling || muted { return .gray }
        if sending || (live && voice.isThinking) { return .orange }
        if recording { return .pink }
        if speaking { return .blue }
        return .teal
    }
    private var headline: String {
        if cancelling { return "Release to cancel" }
        if sending { return "Sending…" }
        if recording { return voice.turnState.latched ? "Tap to send" : "Release to send" }
        if muted { return "Muted" }
        if live && voice.isThinking { return "Thinking…" }
        if speaking { return "Speaking…" }
        if live { return "Listening…" }
        return "Tap or hold to talk"
    }
    private var hint: String {
        if cancelling { return "Slide back to keep recording" }
        if voice.sendWhenReady { return "Sends when connected" }
        if sending { return "Microphone off" }
        if live { return muted ? "Tap to unmute" : "Live · Tap to mute" }
        if recording {
            if !voice.turnState.latched { return "Slide away to cancel" }
            return voice.turnState.autoSend ? "Sends after a 1.5 s pause" : "Recording · Tap when ready"
        }
        if speaking { return "Microphone off" }
        return voice.turnState.autoSend ? "Tap for auto-send, or hold and release" : "Tap to record, tap again to send"
    }

    var body: some View {
        VStack(spacing: compact ? 2 : 14) {
            if voice.callActive && !mine {
                Text("Another voice session is active.").font(.caption)
                Button("End other session") { voice.stopVoice() }.tint(.red)
            } else {
                // The mic and its labels hold a fixed place at the top; only what's below them
                // changes size, so the button never moves between states.
                microphone
                Text(headline).font(compact ? .headline : .title2.bold()).lineLimit(1)
                if compact {
                    if recording || voice.sendWhenReady { Text(hint).font(.caption2).foregroundStyle(.secondary) }
                } else {
                    Text(hint).font(.subheadline).foregroundStyle(.secondary)
                        .lineLimit(2).frame(height: 44, alignment: .top)
                }
                if compact { actions }
                if mine, let error = voice.voiceLastError {
                    Text(error).font(.caption).foregroundStyle(.red)
                } else if active {
                    if let notice = voice.voiceNotice { Text(notice).font(.caption).foregroundStyle(.secondary) }
                    if !voice.userTranscript.isEmpty {
                        Text(voice.userTranscript).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                    if !voice.assistantTranscript.isEmpty {
                        if let showTranscript {
                            Button(action: showTranscript) {
                                Text(TalkTranscriptPanel.currentSentence(voice.assistantTranscript,
                                                                         spokenCharacters: voice.spokenCharacters) + " ›")
                                    .font(.caption).lineLimit(1)
                            }
                            .buttonStyle(.plain)
                        } else {
                            TalkTranscriptPanel(text: voice.assistantTranscript, spokenCharacters: voice.spokenCharacters,
                                                font: compact ? .caption : .body)
                                .frame(maxHeight: compact ? 100 : 260)
                        }
                    }
                }
                if !compact {
                    Spacer(minLength: 0)
                    actions
                }
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(compact ? 0 : 16)
        .onDisappear {
            pressedAt = nil
            cancelling = false
            if mine && showTranscript == nil { voice.stopVoice() }
        }
    }

    private var microphone: some View {
        let level = active && voice.inputMode.captures ? voice.turnState.level : 0
        return ZStack {
            Circle().fill(color.opacity(0.10)).scaleEffect(1.18 + level * 0.17)
            Circle().fill(color)
            if cancelling || (recording && voice.turnState.latched) {
                Image(systemName: cancelling ? "xmark" : "paperplane.fill")
                    .font(.system(size: diameter * 0.35)).foregroundStyle(.white)
            } else {
                Text(live ? (muted ? "Unmute" : "Mute") : recording ? "Hold" : "Talk")
                    .font(compact ? .headline : .title.bold()).foregroundStyle(.white)
            }
        }
        .frame(width: diameter, height: diameter)
        // Respond on touch-down, before the voice session has caught up.
        .scaleEffect(pressedAt != nil ? 0.92 : 1)
        .animation(.easeOut(duration: 0.08), value: pressedAt != nil)
        .padding(compact ? 4 : 28)
        .accessibilityLabel(Text(headline))
        .simultaneousGesture(DragGesture(minimumDistance: 0)
            .onChanged { value in
                startPress(at: value.time)
                cancelling = movedAway(value.translation)
            }
            .onEnded { value in finishPress(cancel: movedAway(value.translation), at: value.time) })
    }

    @ViewBuilder private var actions: some View {
        if live {
            Button("End Live") { voice.stopVoice() }.buttonStyle(.borderedProminent).tint(.red)
        } else if recording || voice.sendWhenReady {
            Button("Cancel") { cancelPress() }.buttonStyle(.bordered)
        } else {
            HStack(spacing: 6) {
                Button((compact ? "Auto" : "Auto-send") + (voice.turnState.autoSend ? " ✓" : "")) {
                    voice.turn.autoSend.toggle()
                }.buttonStyle(.bordered)
                Button("Live") { voice.beginConversation(agentID: agentID, holding: false) }
                    .buttonStyle(.borderedProminent).tint(.teal)
            }
            .disabled(sending || pressedAt != nil)
            if active { Button("End session") { voice.stopVoice() }.buttonStyle(.borderedProminent).tint(.red) }
        }
    }

    private func movedAway(_ delta: CGSize) -> Bool {
        max(abs(delta.width), abs(delta.height)) > (compact ? 44 : 88)
    }

    /// Times come from the touch events, not handler time: the first press starts audio,
    /// which delays the release handler and used to turn a tap into a hold.
    private func startPress(at time: Date = Date()) {
        guard pressedAt == nil, !sending else { return }
        pressedAt = time
        if !live && !recording { voice.beginConversation(agentID: agentID, holding: true) }
    }

    private func finishPress(cancel: Bool, at time: Date = Date()) {
        guard let start = pressedAt else { return }
        pressedAt = nil
        cancelling = false
        guard active else { return }
        if live {
            if !cancel { voice.toggleMute() }
        } else if recording {
            if cancel { voice.stopVoice() }
            else if voice.turn.latched || voice.turn.lift(after: time.timeIntervalSince(start)) == .send {
                voice.releaseHold()
            }
        }
    }

    private func cancelPress() {
        pressedAt = nil
        cancelling = false
        if recording || (mine && voice.sendWhenReady) { voice.stopVoice() }
    }
}

/// The agent's spoken reply, one sentence per line, highlighted and kept
/// centered as it plays, like synced lyrics.
struct TalkTranscriptPanel: View {
    let text: String
    let spokenCharacters: Int?
    var font: Font = .body

    static func currentSentence(_ text: String, spokenCharacters: Int?) -> String {
        let sentences = SpokenTranscript.sentences(text)
        let index = spokenCharacters.flatMap { SpokenTranscript.activeIndex(in: sentences, spokenCharacters: $0) }
            ?? sentences.count - 1
        return sentences.indices.contains(index) ? sentences[index].text : text
    }

    var body: some View {
        let sentences = SpokenTranscript.sentences(text)
        let active = spokenCharacters.flatMap { SpokenTranscript.activeIndex(in: sentences, spokenCharacters: $0) }
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(sentences.indices, id: \.self) { index in
                        Text(sentences[index].text)
                            .font(index == active ? font.bold() : font)
                            .foregroundStyle(index == active ? Color.blue : Color.primary)
                            .opacity(active == nil || index == active ? 1 : 0.55)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(index)
                    }
                }
                .multilineTextAlignment(.leading)
            }
            .onChange(of: active) { _, index in
                guard let index else { return }
                withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo(index, anchor: .center) }
            }
        }
    }
}

struct GatewayChatScreen: View {
    let agentID: String
    let title: String
    private let model = AppViewModel.shared
    private var chat: AppViewModel.ChatState { model.chatState }
    @State var draft = ""

    private func bubble(_ textValue: String, mine: Bool) -> some View {
        MessageBody(text: textValue, blocks: [], canCopy: true) { id in
            var text = textValue
            if let id {
                guard case let .code(_, _, code)? = MessageSegment.parse(text).first(where: { $0.id == id }) else { return }
                text = code
            }
            #if os(Android)
            AndroidPlatform.shared.copyMessage(text)
            #endif
        }
            .padding(10)
            .background(mine ? Color.blue.opacity(0.2) : Color.secondary.opacity(0.14))
            .cornerRadius(12)
            .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
    }

    private func send() {
        if model.chat.failedDraft == nil, model.chat.send(draft) { draft = "" }
    }

    var body: some View {
        VStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(chat.messages) { message in
                            bubble(message.text, mine: message.isUser)
                        }
                        if !chat.reply.isEmpty { bubble(chat.reply, mine: false) }
                        else if chat.waiting { ProgressView("Thinking…") }
                        if let error = chat.error {
                            Text(error)
                            Button("Reconnect") { model.reconnectPhoneChat(agentID) }
                        } else if !chat.ready { ProgressView("Opening chat…") }
                        else if chat.messages.isEmpty { Text("Start a conversation with \(title).") }
                        Color.clear.frame(height: 1).id("end")
                    }.padding()
                }
                .onChange(of: chat.messages.last?.id) { _, _ in proxy.scrollTo("end", anchor: .bottom) }
                .onChange(of: chat.reply) { _, _ in proxy.scrollTo("end", anchor: .bottom) }
            }
            if let failed = chat.failedDraft {
                VStack(alignment: .leading) {
                    Text("Delivery unconfirmed. Check history before sending again.").font(.caption)
                    Text(verbatim: failed).lineLimit(2)
                    HStack {
                        Button(draft.isEmpty ? "Restore draft" : "Append to draft") {
                            guard model.chat.failedDraft == failed else { return }
                            draft = draft.isEmpty ? failed : draft + "\n" + failed
                            model.chat.discardFailedDraft()
                        }
                        Button("Dismiss") { model.chat.discardFailedDraft() }
                    }
                }.padding(.horizontal)
            }
            HStack {
                TextField("Message", text: $draft).textFieldStyle(.roundedBorder).onSubmit(send)
                Button("Send", action: send)
                    .disabled(!chat.ready || chat.waiting || chat.failedDraft != nil || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }.padding()
        }
        .navigationTitle(title)
        .toolbar {
            ToolbarItem(placement: .automatic) { OpenTalkButton(agentID: agentID, name: title) }
            ToolbarItem(placement: .automatic) { GatewayPrivacyControl() }
        }
        .onAppear { model.showPhoneChat(agentID) }
        .onDisappear { model.hidePhoneChat(agentID) }
        .onChange(of: model.conversationAgentID) { previous, next in
            if previous == agentID && next == nil { model.chat.refreshAfterVoice(agentID: agentID) }
        }
        .onChange(of: model.nodeStatus) { _, _ in model.phoneChatStatusChanged(agentID) }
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
