//
//  AgentSettingsScreen.swift
//  ClawWatch iOS
//
//  Trust controls for the AI agent channel, node/voice setup, and pairing.
//  Everyday controls up top; fallback + niche fields live under "Advanced".
//

import SwiftUI
import AgentCore

struct AgentSettingsScreen: View {

    @State private var showLogin = false
    @State private var confirmSignOut = false
    private let app = AppState.shared
    @AppStorage("appAppearance") private var appearance: AppAppearance = .system
    @State private var token: String = AutoResponderStore.token ?? ""
    @State private var log: [String] = AutoResponderStore.auditLog()
    @State private var node = OpenClawNodeService.shared
    @State private var remoteVoiceURL: String = LiveVoiceService.shared.remoteEndpoint
    @State private var deviceName: String = OpenClawNodeService.shared.displayName
    @State private var showResetConfirm = false
    @State private var showWatchScanner = false
    @State private var watchPairStatus = ""
    @State private var voice = LiveVoiceService.shared
    private let ptt = PTTChannelService.shared
    @State private var voiceBackend = LiveVoiceService.shared.backend
    @State private var voiceModel = LiveVoiceService.shared.talkModel
    @State private var voiceURL: String = LiveVoiceService.shared.endpoint
    @State private var voiceToken: String = LiveVoiceService.shared.voiceToken
    @State private var defaultAgent: String = LiveVoiceService.shared.defaultAgentId
    @State private var autoStop: Bool = LiveVoiceService.shared.autoStopOnSilence
    @State private var silenceTimeout: Double = LiveVoiceService.shared.silenceTimeout
    @State private var showAdvanced = false

    /// The voice endpoint implied by the gateway URL — same scheme + host on
    /// the voice port (shared box). Cloudflare split-hostname setups override it.
    private var voiceURLFromNodeHost: String? {
        LiveVoiceService.voiceURL(fromGateway: node.gatewayURL)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Connections") {
                    NavigationLink("Gateway setup") { GatewaySetup() }
                    if node.hasGateway { GatewayStatus() }
                    if app.isAuthenticated == true || app.isMock {
                        Button("Sign out of Telegram", role: .destructive) { confirmSignOut = true }
                    } else {
                        Button("Connect Telegram") { showLogin = true }
                    }
                }
                // MARK: Appearance
                Section {
                    Picker(selection: $appearance) {
                        ForEach(AppAppearance.allCases) { a in
                            Label(a.label, systemImage: a.symbol).tag(a)
                        }
                    } label: {
                        Label("Appearance", systemImage: "moon.stars")
                    }
                    .pickerStyle(.menu)
                } footer: {
                    Text("Choose Light, Dark, or follow the system setting.")
                }

                // MARK: Consent
                Section {
                    ForEach(AutoResponderStore.Consent.allCases) { c in
                        Toggle(c.label, isOn: Binding(
                            get: { AutoResponderStore.isConsented(c) },
                            set: { enabled in
                                AutoResponderStore.setConsent(c, enabled)
                                if c == .health && enabled { StatusDataService.requestHealthPermissions() }
                            }
                        ))
                    }
                    NavigationLink("App actions") { DeviceActionSettings() }
                    Button("Enable notifications") { NotificationService.requestAuthorization() }
                    if AutoResponderStore.isConsented(.health) {
                        Button("Review Health access") { StatusDataService.requestHealthPermissions() }
                    }
                } header: {
                    Text("Agent may access")
                } footer: {
                    Text("These permissions apply to OpenClaw and designated Telegram chats.")
                }

                // MARK: Live voice (knobs)
                Section {
                    Picker("Voice service", selection: $voiceBackend) {
                        ForEach(LiveVoiceService.Backend.allCases) { backend in
                            Text(backend.label).tag(backend)
                        }
                    }
                    .disabled(voice.state == .live || voice.state == .connecting)
                    .onChange(of: voiceBackend) { _, value in
                        voice.backend = value
                        autoStop = voice.autoStopOnSilence
                    }
                    if voiceBackend == .openClaw {
                        Picker("Conversation model", selection: $voiceModel) {
                            ForEach(LiveVoiceService.TalkModel.allCases) { model in
                                Text(model.label).tag(model)
                            }
                        }
                        .disabled(voice.state == .live || voice.state == .connecting)
                        .onChange(of: voiceModel) { _, value in voice.talkModel = value }
                        Text(voiceModel.explanation).font(.caption).foregroundStyle(.secondary)
                        if voiceModel == .local {
                            Toggle("Filter Live microphone", isOn: Binding(
                                get: { voice.filterLocalLive }, set: { voice.filterLocalLive = $0 }))
                                .disabled(voice.callActive)
                            Text("Keeps pauses together and reduces speaker echo. Turn off to stream continuously.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if !node.agents.isEmpty {
                        Picker("Default agent", selection: $defaultAgent) {
                            Text("None").tag("")
                            ForEach(node.agents) { a in Text(a.name).tag(a.id) }
                        }
                        .onChange(of: defaultAgent) { _, v in voice.defaultAgentId = v }
                    } else {
                        TextField("Default agent id", text: $defaultAgent)
                            .autocorrectionDisabled().textInputAutocapitalization(.never)
                            .onChange(of: defaultAgent) { _, v in voice.defaultAgentId = v }
                    }
                    Toggle("End Live when quiet", isOn: $autoStop)
                        .onChange(of: autoStop) { _, v in voice.autoStopOnSilence = v }
                    if autoStop {
                        HStack {
                            Slider(value: $silenceTimeout, in: 3...30, step: 1)
                                .onChange(of: silenceTimeout) { _, v in voice.silenceTimeout = v }
                            Text("\(Int(silenceTimeout))s").monospacedDigit()
                                .frame(width: 36, alignment: .trailing)
                        }
                    }
                } header: {
                    Text("Live voice")
                } footer: {
                    Text(voiceBackend == .openClaw
                         ? "Uses your Gateway connection. Configure OpenAI Talk and sign in or add an API key on OpenClaw. First use may require device approval for voice. Voice history is kept on the Gateway separately from Telegram."
                         : "Uses the original voice server and its saved endpoint/token. Agents load once the node is connected.")
                }

                Section {
                    Toggle("System Push-to-Talk", isOn: Binding(
                        get: { ptt.isJoined || ptt.isJoining },
                        set: { enabled in
                            if enabled {
                                let name = node.agents.first { $0.id == defaultAgent }?.name ?? defaultAgent
                                ptt.join(agentId: defaultAgent, agentName: name.isEmpty ? "Gateway default" : name)
                            } else { ptt.leave() }
                        }))
                        .disabled(ptt.isJoining || (!ptt.isJoined && (voice.callActive || (voiceBackend == .custom && defaultAgent.isEmpty))))
                    if let error = ptt.lastError { Text(error).font(.caption).foregroundStyle(.red) }
                } footer: {
                    Text(ptt.isJoining ? "Joining…" : ptt.isJoined
                         ? "System button connected to " + ptt.agentName + ". Turn it off to use the in-app microphone."
                         : "Use the iPhone system button to reach your default agent from the Lock Screen.")
                }

                // MARK: Advanced (fallbacks + niche, collapsed)
                Section {
                    DisclosureGroup("Advanced", isExpanded: $showAdvanced) {
                        TextField("Device name (nodes list)", text: $deviceName)
                            .onChange(of: deviceName) { _, v in node.displayName = v }

                        if voiceBackend == .custom {
                            TextField("Remote voice URL (wss://clawvoice.…)", text: $remoteVoiceURL)
                                .autocorrectionDisabled().textInputAutocapitalization(.never)
                                .onChange(of: remoteVoiceURL) { _, v in voice.remoteEndpoint = v }

                            TextField("Voice endpoint override (optional)", text: $voiceURL)
                                .autocorrectionDisabled().textInputAutocapitalization(.never)
                                .onChange(of: voiceURL) { _, v in voice.endpoint = v }
                            if voiceURL.isEmpty {
                                Text("Using node host: \(voice.effectiveEndpoint.isEmpty ? "—" : voice.effectiveEndpoint)")
                                    .font(.caption2).foregroundStyle(.secondary)
                            } else if let derived = voiceURLFromNodeHost, derived != voiceURL {
                                Button {
                                    voiceURL = ""; voice.endpoint = ""
                                } label: {
                                    Label("Reset to node host", systemImage: "arrow.uturn.backward").font(.caption)
                                }
                            }
                            SecureField("Voice token", text: $voiceToken)
                                .autocorrectionDisabled().textInputAutocapitalization(.never)
                                .onChange(of: voiceToken) { _, v in voice.voiceToken = v }
                        } else {
                            Button("Re-pair voice access") { node.resetVoiceAccess() }
                            Text("Talk uses the operator access granted during pairing. You can also add a gateway token in Gateway setup.")
                                .font(.caption2).foregroundStyle(.secondary)
                        }

                        TextField("Command token (optional)", text: $token)
                            .autocorrectionDisabled().textInputAutocapitalization(.never)
                        Button("Save command token") {
                            AutoResponderStore.token = token.isEmpty ? nil : token
                        }

                        Toggle("Natural-language replies", isOn: Binding(
                            get: { AutoResponderStore.isNaturalLanguageEnabled },
                            set: { AutoResponderStore.isNaturalLanguageEnabled = $0 }))
                        Text("Off by default so normal AI replies don’t trigger sensor loops. Explicit #commands always work.")
                            .font(.caption2).foregroundStyle(.secondary)

                        Toggle("Push arrival/departure", isOn: Binding(
                            get: { AutoResponderStore.isContextPushEnabled },
                            set: {
                                AutoResponderStore.isContextPushEnabled = $0
                                if $0 { ContextPushService.shared.start() }
                                else { ContextPushService.shared.stop() }
                            }))
                    }
                } footer: {
                    Text("Device name, custom voice settings, Telegram commands and proactive context.")
                }

                // MARK: Activity
                Section("Recent agent activity") {
                    if log.isEmpty {
                        Text("No activity yet").foregroundStyle(.secondary)
                    } else {
                        ForEach(log.prefix(50), id: \.self) { entry in
                            Text(entry).font(.system(.caption, design: .monospaced))
                        }
                        Button("Clear Log", role: .destructive) {
                            AutoResponderStore.clearAudit(); log = []
                        }
                    }
                }

                // MARK: Pair watch
                Section {
                    Button { showWatchScanner = true } label: {
                        Label("Scan gateway QR for Watch", systemImage: "applewatch.radiowaves.left.and.right")
                    }
                    if !watchPairStatus.isEmpty {
                        Text(watchPairStatus).font(.caption).foregroundStyle(.secondary)
                    }
                } footer: {
                    Text("The watch has no camera — scan a code from openclaw qr --voice-node here and the phone sends it to the watch, which pairs on its own. A combined phone-and-watch code pairs both in one scan from Gateway setup.")
                }

                // MARK: Reset
                Section {
                    Button("Reset OpenClaw Setup", role: .destructive) { showResetConfirm = true }
                } footer: {
                    Text("Clears the gateway URL, tokens, agents, voice config, and this device's identity. You'll reconfigure and re-approve.")
                }

                Section("About") {
                    Text(AppBuildInfo.line()).font(.caption).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Settings")
            .onAppear {
                defaultAgent = voice.defaultAgentId
                voiceBackend = voice.backend
                voiceModel = voice.talkModel
                log = AutoResponderStore.auditLog()
            }
            .sheet(isPresented: $showLogin) { LoginView() }
            .onChange(of: app.isAuthenticated) { _, ready in if ready == true { showLogin = false } }
            .confirmationDialog("Sign out of Telegram on this iPhone?", isPresented: $confirmSignOut, titleVisibility: .visible) {
                Button("Sign out", role: .destructive) { LoginViewModel.logout() }
            } message: {
                Text("Secret Chats on this device will be lost. Your OpenClaw connection stays active.")
            }
            .sheet(isPresented: $showWatchScanner) {
                NavigationStack {
                    QRScannerView { code in
                        if let (url, bt) = OpenClawNodeService.decodeSetupCode(code), OpenClawNodeService.validGateway(url), !bt.isEmpty {
                            let sent = WatchBridge.shared.sendPairingToWatch(url: url, bootstrapToken: bt)
                            watchPairStatus = sent
                                ? "Sent to watch — open AgentOnDemand on the watch to finish pairing."
                                : "Couldn't reach the watch app. Make sure it's installed."
                        } else {
                            watchPairStatus = "That QR isn't an OpenClaw setup code."
                        }
                        showWatchScanner = false
                    }
                    .ignoresSafeArea()
                    .navigationTitle("Scan a fresh gateway QR")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Cancel") { showWatchScanner = false } } }
                }
            }
            .confirmationDialog("Reset OpenClaw Setup?", isPresented: $showResetConfirm, titleVisibility: .visible) {
                Button("Reset everything", role: .destructive) {
                    node.resetSetup()
                    deviceName = node.displayName
                    remoteVoiceURL = ""
                    voiceURL = ""; voiceToken = ""; defaultAgent = ""
                    voiceBackend = .openClaw; voiceModel = .gateway
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This unpairs this device from the gateway and clears all config.")
            }
        }
    }
}
