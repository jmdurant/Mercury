import SwiftUI
#if os(watchOS)
import WatchKit
#else
import UIKit
#endif
import AgentCore

/// Both Apple apps can pair directly. The phone can also relay a separate code to the Watch.
struct GatewaySetup: View {
    @Environment(\.dismiss) private var dismiss
    private let node = OpenClawNodeService.shared
    private let discovery = NodeDiscoveryService.shared
    @State private var code = ""
    @State private var primary = OpenClawNodeService.shared.gatewayURL
    @State private var remote = OpenClawNodeService.shared.remoteURL
    @State private var token = OpenClawNodeService.shared.token
    @State private var clientID = CloudflareAccess.clientId
    @State private var clientSecret = CloudflareAccess.clientSecret
    @State private var error: String?
    @State private var confirm = false
    var discoverOnOpen = false

    var body: some View {
        Form {
            Section {
                #if os(iOS)
                GatewayScanButton { dismiss() }
                #endif
                SecureField("Setup code", text: $code)
                Button("Pair with code") {
                    guard node.applySetupCode(code) else {
                        error = "Use a fresh OpenClaw setup code with a valid gateway address."
                        return
                    }
                    dismiss()
                }.disabled(code.isEmpty)
            } footer: {
                Text("Run `openclaw qr --setup-code-only` on your gateway. Use a new code for each device.")
            }
            Section {
                Button {
                    discovery.isBrowsing ? discovery.stop() : discovery.start()
                } label: {
                    Label(discovery.isBrowsing ? "Stop searching" : "Find on Wi-Fi", systemImage: "wifi")
                }
                if discovery.isBrowsing && discovery.gateways.isEmpty {
                    ProgressView("Looking for gateways…")
                }
                ForEach(discovery.gateways) { gateway in
                    Button {
                        discovery.stop()
                        if primary != gateway.url {
                            primary = gateway.url
                            remote = ""
                        }
                    } label: {
                        VStack(alignment: .leading) {
                            Text(gateway.name)
                            Text(gateway.url).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
            } footer: {
                Text("Select a gateway to fill in its address, then review and connect below.")
            }
            Section("Manual setup") {
                TextField("Gateway URL", text: $primary)
                TextField("Remote wss:// URL", text: $remote)
                SecureField("Gateway token", text: $token)
            }
            Section("Cloudflare Access (optional)") {
                TextField("Client ID", text: $clientID)
                SecureField("Client secret", text: $clientSecret)
            }
            Section {
                Button("Save and connect") {
                    if primary != node.gatewayURL || remote != node.remoteURL { confirm = true }
                    else { save() }
                }
                .confirmationDialog("Connect to this gateway?", isPresented: $confirm, titleVisibility: .visible) {
                    Button("Connect") { save() }
                } message: {
                    Text([primary, remote].filter { !$0.isEmpty }.joined(separator: "\n"))
                }
            } footer: {
                Text("Use wss:// for remote access. Private Wi-Fi addresses can use ws://. Changing an address clears saved credentials from this form.")
            }
        }
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
        .navigationTitle("Gateway setup")
        .onAppear { if discoverOnOpen { discovery.start() } }
        .onDisappear { discovery.stop() }
        .onChange(of: primary) { old, value in
            if old == node.gatewayURL && value != old && remote == node.remoteURL { remote = "" }
            clearCredentials()
        }
        .onChange(of: remote) { _, _ in clearCredentials() }
        .alert("Gateway setup", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") { error = nil }
        } message: { Text(error ?? "") }
    }

    private func clearCredentials() {
        token = ""
        clientID = ""
        clientSecret = ""
    }

    private func save() {
        let local = primary.trimmingCharacters(in: .whitespacesAndNewlines)
        let tunnel = remote.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = clientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !local.isEmpty || !tunnel.isEmpty,
              local.isEmpty || OpenClawNodeService.validGateway(local),
              tunnel.isEmpty || OpenClawNodeService.validGateway(tunnel, remote: true) else {
            error = "Enter a valid gateway or secure remote URL."
            return
        }
        guard id.isEmpty == secret.isEmpty else {
            error = "Provide both Cloudflare fields or leave both empty."
            return
        }
        guard node.configureGateway(primary: local, remote: tunnel,
                                    gatewayToken: token.trimmingCharacters(in: .whitespacesAndNewlines),
                                    clientID: id, clientSecret: secret) else {
            error = node.lastEvent
            return
        }
        dismiss()
    }
}

#if os(iOS)
struct GatewayScanButton: View {
    var paired: () -> Void = {}
    @State private var scanning = false
    @State private var result: String?
    @State private var invalid = false

    var body: some View {
        Button { scanning = true } label: {
            Label("Scan gateway QR", systemImage: "qrcode.viewfinder")
                .frame(maxWidth: .infinity)
        }
        .sheet(isPresented: $scanning, onDismiss: {
            guard let result else { return }
            self.result = nil
            if OpenClawNodeService.shared.applySetupCode(result) { paired() }
            else { invalid = true }
        }) {
            NavigationStack {
                QRScannerView { value in
                    result = value
                    scanning = false
                }
                .navigationTitle("Scan OpenClaw QR")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Cancel") { scanning = false } }
            }
        }
        .alert("Could not pair", isPresented: $invalid) {
            Button("OK") {}
        } message: {
            Text("Scan a fresh code from openclaw qr on your gateway. Telegram login codes only work in Telegram.")
        }
    }
}
#endif

struct GatewayStatus: View {
    private let node = OpenClawNodeService.shared

    var body: some View {
        Label(node.status == .pending ? "Awaiting approval" : node.status.rawValue.capitalized,
              systemImage: node.status == .connected ? "checkmark.circle.fill" : "network")
            .foregroundStyle(node.status == .connected ? Color.green : Color.primary)
        if !node.lastEvent.isEmpty && node.status != .idle {
            Text(node.lastEvent).font(.caption).foregroundStyle(.secondary)
                #if os(iOS)
                .textSelection(.enabled)
                #endif
        }
        if node.status == .idle || node.status == .error {
            Button("Connect") { node.start() }
        } else {
            Button("Disconnect") { node.stop() }
        }
    }
}

/// Voice belongs to the displayed agent. Never retarget a running call or
/// use the global default when a chat explicitly selects the gateway default.
struct AgentVoiceControls: View {
    let agentID: String
    var linkedName: String? = nil
    var openChat: (() -> Void)? = nil

    private let voice = LiveVoiceService.shared
    @Environment(\.scenePhase) private var phase
    @GestureState private var pressing = false
    private var mine: Bool { voice.conversationAgentID == agentID }
    private var active: Bool { mine && voice.callActive }
    private var handsFree: Bool { active && !voice.inputMode.pushToTalk }
    private var status: String {
        if voice.state == .connecting { return "Connecting…" }
        if voice.isSpeaking { return "Speaking" }
        switch voice.inputMode {
        case .held: return "Mic on"
        case .released: return "Mic off"
        case .handsFree: return "Listening"
        case .muted: return "Muted"
        }
    }

    var body: some View {
        VStack(spacing: 6) {
            if let linkedName { Text("Telegram text · Voice with " + linkedName).font(.caption) }
            #if os(iOS)
            if PTTChannelService.shared.isJoined {
                Button("Leave system Push-to-Talk") { PTTChannelService.shared.leave() }
            } else { actions }
            #else
            actions
            #endif
        }
        .onChange(of: pressing) { _, down in
            if down, phase == .active { voice.beginConversation(agentID: agentID, holding: true) }
            else if mine { voice.releaseHold() }
        }
        .onChange(of: phase) { _, next in
            if next != .active && mine { voice.releaseHold() }
        }
        .onDisappear { if mine { voice.stop() } }
    }

    @ViewBuilder private var actions: some View {
        if voice.callActive && !mine {
            Button("End other voice session") { voice.stop() }.tint(.red)
            if let openChat { Button("Chat", action: openChat) }
        } else {
            #if os(watchOS)
            if !handsFree { holdButton }
            #endif
            HStack {
                if handsFree {
                    Button(voice.inputMode == .muted ? "Unmute" : "Mute") { voice.toggleMute() }
                        .disabled(voice.state != .live)
                } else {
                    Button("Talk") { voice.beginConversation(agentID: agentID, holding: false) }
                        .disabled(pressing)
                        .tint(.blue)
                    #if os(iOS)
                    holdButton
                    #endif
                }
                if active {
                    Button("End") { voice.stop() }.tint(.red)
                } else if let openChat {
                    Button("Chat", action: openChat)
                }
            }
            .buttonStyle(.bordered)
            #if os(iOS)
            .controlSize(.large)
            #endif
            if mine, let error = voice.lastError {
                Text(error).font(.caption).foregroundStyle(.red)
            } else if active {
                Text(status).font(.caption.bold()).foregroundStyle(.secondary)
                if let notice = voice.notice { Text(notice).font(.caption) }
                if !voice.userTranscript.isEmpty { Text(voice.userTranscript).font(.caption).lineLimit(2) }
                if !voice.assistantTranscript.isEmpty { Text(voice.assistantTranscript).lineLimit(3) }
            }
        }
    }

    private var holdButton: some View {
        VStack(spacing: 3) {
            #if os(watchOS)
            Image(systemName: "mic.fill").font(.title3)
            #endif
            Text(pressing ? (voice.state == .connecting ? "Keep holding…" : "Release to finish") : "Hold to talk")
                .font(.headline)
        }
        .frame(maxWidth: .infinity, minHeight: openChat == nil ? 46 : 72)
        .background(pressing ? Color.red.opacity(0.25) : Color.blue.opacity(0.2), in: Capsule())
        .contentShape(Capsule())
        .gesture(DragGesture(minimumDistance: 0).updating($pressing) { _, value, _ in value = true })
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Keep pressing to speak. Release to stop the microphone.")
    }
}

struct GatewayConversation: View {
    let agentID: String
    let name: String
    private let node = OpenClawNodeService.shared
    private let chat = OpenClawNodeService.shared.chat
    @State private var draft = ""
    @Environment(\.scenePhase) private var phase
    @State private var showPrivacy = false

    #if os(watchOS)
    @State private var typing = false
    #endif

    var body: some View {
        Group {
            #if os(watchOS)
            if typing {
                messages
                    .toolbar {
                        Button("Voice", systemImage: "waveform") { typing = false }
                    }
            } else {
                ScrollView {
                    AgentVoiceControls(agentID: agentID, openChat: { typing = true })
                }
            }
            #else
            messages
            #endif
        }
        .navigationTitle(name)
        .toolbar {
            #if os(watchOS)
            if typing {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Saved chat", systemImage: "info.circle") { showPrivacy = true }
                }
            }
            #else
            Button("Saved chat") { showPrivacy = true }
            #endif
        }
        .alert("Chat privacy", isPresented: $showPrivacy) {
            if let url = node.controlURL {
                Button("Open Control UI") {
                    #if os(watchOS)
                    WKApplication.shared().openSystemURL(url)
                    #else
                    UIApplication.shared.open(url)
                    #endif
                }
            }
            Button("Close", role: .cancel) {}
        } message: { Text(ChatPrivacy.gatewayNotice) }
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .onAppear { connect() }
        .onDisappear { chat.close() }
        .onChange(of: LiveVoiceService.shared.conversationAgentID) { previous, next in
            if previous == agentID && next == nil { chat.refreshAfterVoice(agentID: agentID) }
        }
        .onChange(of: chat.failedDraft) { _, text in if let text, draft.isEmpty { draft = text } }
        .onChange(of: node.status) { _, status in
            if status == .connected && phase == .active { connect() }
            if status == .pending || status == .error { chat.fail(node.lastEvent) }
        }
        .onChange(of: phase) { _, state in
            if state == .background { chat.close() }
            if state == .active && node.status == .connected && !chat.ready { connect() }
        }
    }

    private var messages: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if chat.messages.isEmpty && chat.ready {
                        Text("Start a conversation with \(name).").foregroundStyle(.secondary)
                    }
                    ForEach(chat.messages) { message in
                        bubble(message.text, mine: message.isUser)
                    }
                    if !chat.reply.isEmpty {
                        bubble(chat.reply, mine: false)
                    } else if chat.waiting {
                        ProgressView("Thinking…")
                    }
                    if let error = chat.error {
                        Text(error).font(.caption).foregroundStyle(.secondary)
                        Button("Reconnect", action: connect)
                    } else if !chat.ready {
                        ProgressView("Opening chat…")
                    }
                    Color.clear.frame(height: 1).id("end")
                }.padding(.horizontal)
            }
            .onChange(of: chat.messages.last?.id) { _, _ in proxy.scrollTo("end") }
            .onChange(of: chat.reply) { _, _ in proxy.scrollTo("end") }
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 6) {
                #if os(iOS)
                AgentVoiceControls(agentID: agentID)
                #endif
                composer
            }
            .padding(.horizontal)
            .padding(.vertical, 4)
        }
    }

    private var composer: some View {
        HStack {
            TextField("Message", text: $draft)
                #if os(iOS)
                .textFieldStyle(.roundedBorder)
                .onSubmit(send)
                #endif
            Button(action: send) { Image(systemName: "arrow.up.circle.fill").font(.title2) }
                .accessibilityLabel("Send")
                .disabled(!chat.ready || chat.waiting || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private func bubble(_ text: String, mine: Bool) -> some View {
        Text(text)
            #if os(iOS)
            .textSelection(.enabled)
            #endif
            .padding(10)
            .background(mine ? Color.accentColor.opacity(0.22) : Color.secondary.opacity(0.15),
                        in: RoundedRectangle(cornerRadius: 14))
            .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
    }

    private func connect() {
        if node.status == .idle || node.status == .error { node.start() }
        if node.status == .connected { node.openChat(agentID: agentID) }
        else if node.status != .connecting { chat.fail(node.lastEvent) }
    }

    private func send() {
        if chat.send(draft) { draft = "" }
    }
}

extension OpenClawNodeService {
    var inboxAgents: [OCAgent] {
        guard status == .connected else { return [] }
        return agents.isEmpty ? [.init(id: agentsDefaultId, name: "Gateway agent")] : agents
    }

    @MainActor
    func inboxAgent(for chat: Int64) -> OCAgent? {
        guard let id = ConversationInbox.shared.linkedAgent(chat, gateway: voiceGatewayIdentity) else { return nil }
        return inboxAgents.first { $0.id == id }
    }
}

/// Grouping two entry points never changes the Telegram command allowlist.
struct InboxLinkOptions: View {
    let chatID: Int64
    private let node = OpenClawNodeService.shared
    private let inbox = ConversationInbox.shared

    var body: some View {
        let gateway = node.voiceGatewayIdentity
        let current = inbox.linkedAgent(chatID, gateway: gateway)
        List {
            if let current {
                Section("Linked agent") {
                    Text(node.agents.first { $0.id == current }?.name ?? current)
                    Button("Unlink from inbox") { inbox.link(chat: chatID, to: nil, gateway: gateway) }
                }
            }
            Section {
                if node.agents.isEmpty {
                    Text("Connect OpenClaw to link an agent.").foregroundStyle(.secondary)
                }
                ForEach(node.agents) { agent in
                    if inbox.linkedChat(agent.id, gateway: gateway) == nil {
                        Button("Link " + agent.name) { inbox.link(chat: chatID, to: agent.id, gateway: gateway) }
                    } else if current != agent.id {
                        Text(agent.name + " · Already linked").foregroundStyle(.secondary)
                    }
                }
            } footer: {
                Text("One inbox entry with separate histories. Talk uses the linked agent. Device access stays unchanged.")
            }
        }
        .disabled(LiveVoiceService.shared.callActive)
        .navigationTitle("Inbox link")
    }
}

/// Keep action approval accessible without a Telegram login or a paired phone.
struct DeviceActionPrompts: ViewModifier {
    @Environment(\.scenePhase) private var phase
    #if os(watchOS)
    @Environment(\.isLuminanceReduced) private var dimmed
    #endif
    private let review = DeviceActionReview.shared

    func body(content: Content) -> some View {
        let pending = review.pending
        content
            .onChange(of: phase, initial: true) { _, next in
                #if os(watchOS)
                review.foreground = next == .active && !dimmed
                #else
                review.foreground = next == .active
                #endif
            }
            #if os(watchOS)
            .onChange(of: dimmed) { _, reduced in
                review.foreground = phase == .active && !reduced
            }
            #endif
            .sheet(item: Binding(get: { pending }, set: { value in
                if value == nil, let pending { review.answer(pending.id, allow: false) }
            })) { request in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(request.source).font(.caption).foregroundStyle(.secondary)
                        Text(request.action.kind.label + "?").font(.headline)
                        Text(verbatim: request.action.detail).fixedSize(horizontal: false, vertical: true)
                        #if os(watchOS)
                        if request.action.kind == .link {
                            Text("Only links supported by watchOS can open here.").font(.caption)
                        }
                        #else
                        if request.action.kind == .shortcut {
                            Text("This runs the saved Shortcut on your iPhone.").font(.caption)
                        }
                        #endif
                        Button("Allow once") { review.answer(request.id, allow: true) }
                            .buttonStyle(.borderedProminent)
                        Button("Decline", role: .cancel) { review.answer(request.id, allow: false) }
                            .buttonStyle(.bordered)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                }
                .onDisappear { review.answer(request.id, allow: false) }
                #if os(iOS)
                .presentationDetents([.medium, .large])
                #endif
            }
    }
}

struct DeviceActionSettings: View {
    private let review = DeviceActionReview.shared

    private func modePicker(_ kind: DeviceAction.Kind) -> some View {
        Picker(kind.label, selection: Binding(
            get: { review.mode(for: kind) },
            set: { review.setMode($0, for: kind) }
        )) {
            ForEach(DeviceAction.Mode.allCases) { mode in
                Text(mode.label).tag(mode)
            }
        }
        #if os(watchOS)
        .pickerStyle(.navigationLink)
        #endif
    }

    var body: some View {
        List {
            Section {
                ForEach(DeviceAction.Kind.common) { kind in modePicker(kind) }
                #if os(iOS)
                modePicker(.reminder)
                #endif
            } header: {
                Text("OpenClaw & Telegram")
            } footer: {
                Text("Automatic actions run without asking for your paired gateway and Telegram chats marked as agents. Ask every time needs the app open.")
            }
            Section {
                modePicker(.telegramCall)
                modePicker(.music)
            } header: {
                Text("Telegram only")
            } footer: {
                Text("Calls require one matching contact. Music also requires Media access.")
            }
            #if os(iOS)
            Section {
                modePicker(.shortcut)
                if review.mode(for: .shortcut) != .disabled {
                    TextField("Exact Shortcut name", text: Binding(
                        get: { review.shortcutName },
                        set: { review.shortcutName = $0 }
                    ))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                }
            } header: {
                Text("OpenClaw only")
            } footer: {
                Text("Only the named Shortcut can run. Leave the name blank to allow none. No input is passed to it.")
            }
            #endif
            Section {
                #if os(iOS)
                Text("Enable Actions in Agent settings. Directions also require Location and reminders require Calendar.")
                #else
                Text("Enable Actions in Agent settings. Directions also require Location.")
                #endif
            }
            .font(.footnote).foregroundStyle(.secondary)
        }
        .navigationTitle("App actions")
    }
}
