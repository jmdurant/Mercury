import SwiftUI
import AgentCore

struct ContentView: View {
    @State var model = AppViewModel.shared
    @State var selectedTab = "chats"
    @State var pasteCode = ""
    @State var showResetConfirm = false

    init() {}

    var body: some View {
        TabView(selection: $selectedTab) {
            TelegramChatsTab()
                .tag("chats")
                .tabItem { Label("Chats", systemImage: "message.fill") }

            voiceTab
                .tag("voice")
                .tabItem { Label("Voice", systemImage: "waveform") }

            nodeTab
                .tag("node")
                .tabItem { Label("Node", systemImage: "network") }

            settingsTab
                .tag("settings")
                .tabItem { Label("Settings", systemImage: "gearshape") }
        }
        .onChange(of: model.voiceTabRequest) { _, _ in selectedTab = "voice" }
    }

    // MARK: - Voice Tab

    private var voiceTab: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    Circle()
                        .fill(voiceOrbColor)
                        .frame(width: 112, height: 112)
                        .overlay(
                            Image(systemName: "waveform")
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
                            systemImage: model.voiceState == .live || model.voiceState == .connecting ? "phone.down.fill" : "mic.fill"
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

    // MARK: - Node Tab

    private var nodeTab: some View {
        NavigationStack {
            List {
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
                }

                Section("Pair with Setup QR or Code") {
                    Button {
                        model.scanSetupQR()
                    } label: {
                        Label("Scan Setup QR", systemImage: "qrcode.viewfinder")
                    }
                    TextField("or paste `openclaw qr` setup code", text: $pasteCode)
                    Button("Apply Setup Code") {
                        if model.applySetupCode(pasteCode) {
                            pasteCode = ""
                        }
                    }
                    .disabled(pasteCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                Section("Local Network Discovery") {
                    Button(model.isDiscovering ? "Stop Searching" : "Find Gateway on Wi-Fi") {
                        model.toggleDiscovery()
                    }
                    ForEach(model.discoveredGateways) { gw in
                        Button {
                            model.selectDiscoveredGateway(gw)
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

    // MARK: - Settings Tab

    private var settingsTab: some View {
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

                Section("Gateway Connection") {
                    TextField("LAN URL (ws://192.168.x.x:18789)", text: $model.gatewayURL)
                    TextField("Remote Tunnel (wss://gateway.example.com)", text: $model.remoteURL)
                    SecureField("Gateway Token", text: $model.gatewayToken)
                    TextField("Device Name", text: $model.deviceName)
                    Toggle("Auto-connect on launch", isOn: $model.isAutoConnect)
                }

                Section("Cloudflare Access (Optional)") {
                    TextField("CF-Access-Client-Id", text: $model.cfClientId)
                    SecureField("CF-Access-Client-Secret", text: $model.cfClientSecret)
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
