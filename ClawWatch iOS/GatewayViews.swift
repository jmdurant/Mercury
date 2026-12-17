import SwiftUI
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

struct GatewayConversation: View {
    let agentID: String
    let name: String
    private let node = OpenClawNodeService.shared
    private let chat = OpenClawNodeService.shared.chat
    @State private var draft = ""
    @Environment(\.scenePhase) private var phase

    var body: some View {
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
            HStack {
                TextField("Message", text: $draft)
                    #if os(iOS)
                    .textFieldStyle(.roundedBorder)
                    #endif
                Button(action: send) { Image(systemName: "arrow.up.circle.fill").font(.title2) }
                    .accessibilityLabel("Send")
                    .disabled(!chat.ready || chat.waiting || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal)
            .padding(.vertical, 4)
        }
        .navigationTitle(name)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .onAppear { connect() }
        .onDisappear { chat.close() }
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

struct GatewayChats: View {
    private let node = OpenClawNodeService.shared
    @Binding var selection: OpenClawNodeService.OCAgent?

    var body: some View {
        if node.agents.isEmpty {
            Button { selection = .init(id: node.agentsDefaultId, name: "Agent") } label: {
                Label("Message agent", systemImage: "message.fill")
            }
        } else {
            ForEach(node.agents) { agent in
                Button { selection = agent } label: {
                    Label(agent.name, systemImage: "message.fill")
                }
            }
        }
    }
}
