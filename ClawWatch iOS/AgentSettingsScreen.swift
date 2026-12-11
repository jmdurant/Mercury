//
//  AgentSettingsScreen.swift
//  ClawWatch iOS
//
//  Trust controls for the AI agent channel, node/voice setup, and pairing.
//  Everyday controls up top; fallback + niche fields live under "Advanced".
//

import SwiftUI

struct AgentSettingsScreen: View {

    @Binding var isPresented: Bool
    @AppStorage("appAppearance") private var appearance: AppAppearance = .system
    @State private var token: String = AutoResponderStore.token ?? ""
    @State private var log: [String] = AutoResponderStore.auditLog()
    @State private var node = OpenClawNodeService.shared
    @State private var nodeURL: String = OpenClawNodeService.shared.gatewayURL
    @State private var nodeToken: String = OpenClawNodeService.shared.token
    @State private var remoteURL: String = OpenClawNodeService.shared.remoteURL
    @State private var remoteVoiceURL: String = LiveVoiceService.shared.remoteEndpoint
    @State private var deviceName: String = OpenClawNodeService.shared.displayName
    @State private var showResetConfirm = false
    @State private var showScanner = false
    @State private var pasteCode = ""
    @State private var setupError = false

    private func pair(_ code: String) {
        guard node.applySetupCode(code) else { setupError = true; return }
        nodeURL = node.gatewayURL
        remoteURL = node.remoteURL
        nodeToken = node.token
        cfId = CloudflareAccess.clientId
        cfSecret = CloudflareAccess.clientSecret
        pasteCode = ""
    }

    @State private var showWatchScanner = false
    @State private var watchPairStatus = ""
    @State private var cfId: String = CloudflareAccess.clientId
    @State private var cfSecret: String = CloudflareAccess.clientSecret
    @State private var discovery = NodeDiscoveryService.shared
    @State private var voice = LiveVoiceService.shared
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
                    if AutoResponderStore.isConsented(.health) {
                        Button("Review Health access") { StatusDataService.requestHealthPermissions() }
                    }
                } header: {
                    Text("Agent may access")
                } footer: {
                    Text("Controls which data and actions designated assistant chats can request.")
                }

                // MARK: Node (primary setup)
                Section {
                    LabeledContent("Status", value: node.status.rawValue)
                    if !node.lastEvent.isEmpty {
                        Text(node.lastEvent).font(.caption).foregroundStyle(.secondary)
                    }
                    Button { showScanner = true } label: {
                        Label("Scan setup QR", systemImage: "qrcode.viewfinder")
                    }
                    HStack {
                        SecureField("or paste setup code", text: $pasteCode)
                            .autocorrectionDisabled().textInputAutocapitalization(.never)
                        Button("Apply") {
                            pair(pasteCode)
                        }
                        .disabled(pasteCode.isEmpty)
                    }
                    Button(node.status == .connected || node.status == .connecting || node.status == .pending
                           ? "Disconnect Node" : "Connect as Node") {
                        if node.status == .idle || node.status == .error { node.start() }
                        else { node.stop() }
                    }
                    Button {
                        discovery.isBrowsing ? discovery.stop() : discovery.start()
                    } label: {
                        Label(discovery.isBrowsing ? "Searching…" : "Find on network",
                              systemImage: "wifi.router")
                    }
                    ForEach(discovery.gateways) { gw in
                        Button {
                            node.useDiscovered(endpoint: gw.endpoint, tls: gw.tls, url: gw.url)
                            nodeURL = gw.url; discovery.stop()
                        } label: {
                            VStack(alignment: .leading) {
                                Text(gw.name).font(.caption)
                                Text(gw.url).font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                } header: {
                    Text("OpenClaw node")
                } footer: {
                    Text("Scan the QR from `openclaw qr`, or Find on network. First connect needs approval on the gateway.")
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
                    Toggle("Auto-stop when quiet", isOn: $autoStop)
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

                // MARK: Advanced (fallbacks + niche, collapsed)
                Section {
                    DisclosureGroup("Advanced", isExpanded: $showAdvanced) {
                        Text("Connection — normally filled by scan / Find on network")
                            .font(.caption2).foregroundStyle(.secondary)
                        TextField("ws://127.0.0.1:18789", text: $nodeURL)
                            .autocorrectionDisabled().textInputAutocapitalization(.never)
                            .onChange(of: nodeURL) { _, v in node.gatewayURL = v }
                        SecureField("Gateway token", text: $nodeToken)
                            .autocorrectionDisabled().textInputAutocapitalization(.never)
                            .onChange(of: nodeToken) { _, v in node.token = v }
                        TextField("Device name (nodes list)", text: $deviceName)
                            .onChange(of: deviceName) { _, v in node.displayName = v }

                        Text("Away-from-home fallback (Cloudflare tunnel)")
                            .font(.caption2).foregroundStyle(.secondary)
                        TextField("Remote gateway URL (wss://gateway.…)", text: $remoteURL)
                            .autocorrectionDisabled().textInputAutocapitalization(.never)
                            .onChange(of: remoteURL) { _, v in node.remoteURL = v }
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
                            Text("For initial voice authorization, enter the Gateway token above. Each device keeps its own Talk credential after approval.")
                                .font(.caption2).foregroundStyle(.secondary)
                        }

                        TextField("CF-Access-Client-Id", text: $cfId)
                            .autocorrectionDisabled().textInputAutocapitalization(.never)
                            .onChange(of: cfId) { _, v in CloudflareAccess.clientId = v }
                        SecureField("CF-Access-Client-Secret", text: $cfSecret)
                            .onChange(of: cfSecret) { _, v in CloudflareAccess.clientSecret = v }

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
                    Text("Manual URLs/tokens, Cloudflare Access, the Telegram command token, and proactive context.")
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
                        Label("Pair Watch (scan its QR)", systemImage: "applewatch.radiowaves.left.and.right")
                    }
                    if !watchPairStatus.isEmpty {
                        Text(watchPairStatus).font(.caption).foregroundStyle(.secondary)
                    }
                } footer: {
                    Text("The watch has no camera — scan a second setup code here and the phone sends it to the watch, which pairs on its own. Approve the watch separately on the gateway.")
                }

                // MARK: Reset
                Section {
                    Button("Reset OpenClaw Setup", role: .destructive) { showResetConfirm = true }
                } footer: {
                    Text("Clears the gateway URL, tokens, agents, voice config, and this device's identity. You'll reconfigure and re-approve.")
                }
            }
            .navigationTitle("Agent Access")
            .alert("Could not pair", isPresented: $setupError) {
                Button("OK") {}
            } message: {
                Text("Use a fresh OpenClaw code with a valid local or secure gateway address and bootstrap token.")
            }
            .sheet(isPresented: $showScanner) {
                NavigationStack {
                    QRScannerView { code in
                        pair(code)
                        showScanner = false
                    }
                    .ignoresSafeArea()
                    .navigationTitle("Scan setup QR")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Cancel") { showScanner = false } } }
                }
            }
            .sheet(isPresented: $showWatchScanner) {
                NavigationStack {
                    QRScannerView { code in
                        if let (url, bt) = OpenClawNodeService.decodeSetupCode(code), OpenClawNodeService.validGateway(url), !bt.isEmpty {
                            let sent = WatchBridge.shared.sendPairingToWatch(url: url, bootstrapToken: bt)
                            watchPairStatus = sent
                                ? "Sent to watch — open AgentOnDemand on the watch, then approve it on the gateway."
                                : "Couldn't reach the watch app. Make sure it's installed."
                        } else {
                            watchPairStatus = "That QR isn't an OpenClaw setup code."
                        }
                        showWatchScanner = false
                    }
                    .ignoresSafeArea()
                    .navigationTitle("Scan the watch's QR")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Cancel") { showWatchScanner = false } } }
                }
            }
            .confirmationDialog("Reset OpenClaw Setup?", isPresented: $showResetConfirm, titleVisibility: .visible) {
                Button("Reset everything", role: .destructive) {
                    node.resetSetup()
                    nodeURL = ""; nodeToken = ""; deviceName = node.displayName
                    remoteURL = ""; remoteVoiceURL = ""
                    voiceURL = ""; voiceToken = ""; defaultAgent = ""
                    voiceBackend = .openClaw; voiceModel = .gateway
                    cfId = ""; cfSecret = ""
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This unpairs this device from the gateway and clears all config.")
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { isPresented = false }
                }
            }
        }
    }
}
