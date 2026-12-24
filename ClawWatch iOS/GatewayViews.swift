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

/// The visible surface owns only its agent's conversation. Never redirect a
/// running call if the roster or a linked Telegram chat changes.
struct AgentVoiceControls: View {
    let agentID: String
    var openChat: (() -> Void)? = nil
    /// When set, the reply shows as a one-line peek that opens a full transcript elsewhere.
    /// Showing it hides these controls, so the host then ends the session when it leaves.
    var showTranscript: (() -> Void)? = nil
    private let voice = LiveVoiceService.shared
    @Environment(\.scenePhase) private var phase
    @GestureState private var dragTouching = false
    @State private var pressTouching = false
    private var touching: Bool { dragTouching || pressTouching }
    @State private var pressedAt: Date?
    @State private var cancelling = false

    private var mine: Bool { voice.conversationAgentID == agentID }
    private var active: Bool { mine && voice.callActive }
    private var live: Bool { active && !voice.inputMode.pushToTalk }
    private var connecting: Bool { active && voice.state == .connecting }
    private var recording: Bool { active && voice.inputMode == .held }
    /// Talk is still connecting but the mic already records (both modes), so
    /// the controls look ready instead of waiting.
    private var listeningEarly: Bool { connecting && !voice.sendWhenReady && (recording || voice.listeningWhileConnecting) }
    private var sending: Bool { active && voice.turn.sending }
    private var speaking: Bool { active && voice.isSpeaking }
    private var thinking: Bool { live && voice.isThinking }
    private var muted: Bool { live && voice.inputMode == .muted }
    private var compact: Bool {
        #if os(watchOS)
        true
        #else
        false
        #endif
    }
    private var diameter: CGFloat { compact ? 66 : 174 }
    private var color: Color {
        if cancelling || muted { return .gray }
        if (connecting && !listeningEarly) || sending || thinking { return .orange }
        if recording { return .pink }
        if speaking { return .blue }
        return .teal
    }
    private var headline: String {
        if cancelling { return "Release to cancel" }
        if connecting {
            if voice.sendWhenReady { return "Sending…" }
            if recording { return voice.turn.latched ? "Tap to send" : "Release to send" }
            if listeningEarly { return "Listening…" }
            return "Connecting…"
        }
        if sending { return "Sending…" }
        if recording { return voice.turn.latched ? "Tap to send" : "Release to send" }
        if muted { return "Muted" }
        if thinking { return "Thinking…" }
        if speaking { return "Speaking…" }
        if live { return "Listening…" }
        return "Tap or hold to talk"
    }
    private var hint: String {
        if cancelling { return "Slide back to keep recording" }
        if connecting && !listeningEarly {
            return voice.sendWhenReady ? "Sends when connected" : "Wait for the microphone"
        }
        if listeningEarly && !recording { return "Live" }
        if sending { return "Microphone off" }
        if live { return muted ? "Tap to unmute" : "Live · Tap to mute" }
        if recording {
            if !voice.turn.latched { return "Slide away to cancel" }
            return voice.turn.autoSend ? "Sends after a 1.5 s pause" : "Recording · Tap when ready"
        }
        if speaking { return "Microphone off" }
        return voice.turn.autoSend ? "Tap for auto-send, or hold and release" : "Tap to record, tap again to send"
    }

    var body: some View {
        #if os(iOS)
        if PTTChannelService.shared.isJoined || PTTChannelService.shared.isJoining {
            ContentUnavailableView("System Push-to-Talk", systemImage: "waveform",
                description: Text("Use the system button to talk, or turn it off in Settings to use this microphone."))
        } else { surface }
        #else
        surface
        #endif
    }

    private var surface: some View {
        VStack(spacing: compact ? 4 : 14) {
            if voice.callActive && !mine {
                Text("Another voice session is active.").font(.caption)
                Button("End other session") { voice.stop() }.tint(.red)
            } else {
                // The mic and its labels hold a fixed place at the top; only what's below them
                // changes size, so the button never moves between states.
                microphone
                Text(headline).font(compact ? .headline : .title2.bold())
                    .lineLimit(1).minimumScaleFactor(0.75)
                if !compact || recording || live {
                    Text(hint).font(compact ? .caption2 : .subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2, reservesSpace: !compact)
                }
                if mine, let error = voice.lastError {
                    Text(error).font(.caption).foregroundStyle(.red)
                } else if active {
                    if let notice = voice.notice { Text(notice).font(.caption).foregroundStyle(.secondary) }
                    if !voice.userTranscript.isEmpty {
                        Text(voice.userTranscript).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                    if !voice.assistantTranscript.isEmpty {
                        if let showTranscript {
                            Button(action: showTranscript) {
                                Label(TalkTranscriptPanel.currentSentence(voice.assistantTranscript,
                                                                          spokenCharacters: voice.spokenCharacters),
                                      systemImage: "text.quote")
                                    .font(.caption).lineLimit(1)
                            }
                            .buttonStyle(.plain)
                        } else {
                            TalkTranscriptPanel(text: voice.assistantTranscript, spokenCharacters: voice.spokenCharacters,
                                                maxHeight: compact ? 90 : 240, font: compact ? .caption : .body)
                        }
                    }
                }
                if !compact { Spacer(minLength: 0) }
                actions
                    #if os(watchOS)
                    .controlSize(.small)
                    #endif
            }
            if let openChat { Button("Chat", action: openChat) }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onChange(of: touching) { _, down in
            // Cancelled gestures do not call onEnded. Never leave an open mic.
            guard !down, pressedAt != nil else { return }
            #if os(watchOS)
            // Starting the Talk CallKit call takes over the screen and cancels the
            // touch. That is not the user cancelling: switch the press to a tap
            // turn, which keeps recording until a tap (or auto-send) sends it.
            if connecting {
                pressedAt = nil
                cancelling = false
                if recording { _ = voice.turn.lift(after: 0) }
                return
            }
            #endif
            cancelPress()
        }
        .onChange(of: phase) { _, next in
            #if os(watchOS)
            // The CallKit call briefly makes the app inactive while it starts;
            // only leaving the app ends a recording.
            if next == .background && recording { cancelPress() }
            #else
            if next != .active && recording { cancelPress() }
            #endif
        }
        .onDisappear {
            pressedAt = nil
            cancelling = false
            if mine && showTranscript == nil { voice.stop() }
        }
    }

    private var microphone: some View {
        let level = active && voice.inputMode.captures ? voice.turn.level : 0
        return ZStack {
            Circle().fill(color.opacity(0.10)).scaleEffect(1.18 + level * 0.17)
            Circle().stroke(color.opacity(0.32), lineWidth: 1.5).scaleEffect(1.09 + level * 0.09)
            Circle().fill(color.gradient)
            Image(systemName: cancelling ? "xmark" : muted ? "mic.slash.fill" :
                  recording && voice.turn.latched ? "paperplane.fill" : "mic.fill")
                .font(.system(size: diameter * 0.39, weight: .medium))
                .foregroundStyle(.white)
        }
        .frame(width: diameter, height: diameter)
        // Respond on touch-down, before the voice session has caught up.
        .scaleEffect(touching ? 0.92 : 1)
        .brightness(touching ? 0.08 : 0)
        .animation(.easeOut(duration: 0.08), value: touching)
        .animation(.easeOut(duration: 0.12), value: level)
        .padding(compact ? 10 : 32)
        .contentShape(Circle())
        #if os(iOS)
        .gesture(MicPressRecognizer(changed: { translation, touchedAt in
            pressTouching = true
            startPress(at: touchedAt)
            cancelling = movedAway(translation)
        }, ended: { translation, cancelled, liftedAt in
            if !cancelled { finishPress(cancel: movedAway(translation), at: liftedAt) }
            pressTouching = false
        }))
        #else
        .gesture(DragGesture(minimumDistance: 0)
            .updating($dragTouching) { _, down, _ in down = true }
            .onChanged { value in
                startPress(at: value.time)
                cancelling = movedAway(value.translation)
            }
            .onEnded { value in finishPress(cancel: movedAway(value.translation), at: value.time) })
        #endif
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(headline)
        .accessibilityHint(hint)
        .accessibilityAction { startPress(); finishPress(cancel: false) }
    }

    @ViewBuilder private var actions: some View {
        if live {
            Button("End Live") { voice.stop() }.buttonStyle(.borderedProminent).tint(.red)
        } else if recording {
            Button("Cancel") { cancelPress() }.buttonStyle(.bordered).tint(.red)
        } else {
            HStack {
                Button {
                    voice.turn.autoSend.toggle()
                } label: {
                    if compact {
                        Text(voice.turn.autoSend ? "Auto ✓" : "Auto")
                    } else {
                        Label("Auto-send", systemImage: voice.turn.autoSend ? "checkmark.circle.fill" : "circle")
                    }
                }
                .accessibilityLabel("Auto-send after a pause")
                .accessibilityValue(voice.turn.autoSend ? "On" : "Off")
                .tint(voice.turn.autoSend ? .teal : .secondary)
                Button("Live") { voice.beginConversation(agentID: agentID, holding: false) }
                    .buttonStyle(.borderedProminent).tint(.teal)
            }
            .buttonStyle(.bordered)
            .disabled(sending || pressedAt != nil)
            if active { Button("End session") { voice.stop() }.buttonStyle(.borderedProminent).tint(.red) }
        }
    }

    private func movedAway(_ delta: CGSize) -> Bool {
        hypot(delta.width, delta.height) > (compact ? 44 : 88)
    }

    /// Times come from the touch events, not handler time: the first press starts audio on the
    /// main thread, which delays the release handler and used to turn a tap into a hold.
    private func startPress(at time: Date = Date()) {
        guard pressedAt == nil, !sending, phase == .active else { return }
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
            if cancel { voice.stop() }
            else if voice.turn.latched || voice.turn.lift(after: time.timeIntervalSince(start)) == .send {
                voice.releaseHold()
            }
        }
    }

    private func cancelPress() {
        pressedAt = nil
        cancelling = false
        if recording { voice.stop() }
    }
}

#if os(iOS)
/// A press seen by UIKit on touch-down. Scroll views hold SwiftUI gestures back
/// briefly to detect a scroll, which made the microphone feel slow.
private struct MicPressRecognizer: UIGestureRecognizerRepresentable {
    var changed: (_ translation: CGSize, _ touchedAt: Date) -> Void
    var ended: (_ translation: CGSize, _ cancelled: Bool, _ liftedAt: Date) -> Void

    final class Coordinator { var start: CGPoint = .zero }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> TimedPressRecognizer {
        let press = TimedPressRecognizer()
        press.minimumPressDuration = 0
        press.allowableMovement = .greatestFiniteMagnitude
        return press
    }

    func handleUIGestureRecognizerAction(_ recognizer: TimedPressRecognizer, context: Context) {
        let location = context.converter.localLocation
        if recognizer.state == .began { context.coordinator.start = location }
        let start = context.coordinator.start
        let translation = CGSize(width: location.x - start.x, height: location.y - start.y)
        switch recognizer.state {
        case .began, .changed: changed(translation, recognizer.touchedAt)
        case .ended: ended(translation, false, recognizer.liftedAt)
        case .cancelled, .failed: ended(translation, true, recognizer.liftedAt)
        default: break
        }
    }
}

/// Keeps when the finger actually touched and lifted, which a busy main thread can't skew.
private final class TimedPressRecognizer: UILongPressGestureRecognizer {
    private(set) var touchedAt = Date()
    private(set) var liftedAt = Date()

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        touchedAt = Self.date(of: touches.first?.timestamp ?? event.timestamp)
        super.touchesBegan(touches, with: event)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        liftedAt = Self.date(of: touches.first?.timestamp ?? event.timestamp)
        super.touchesEnded(touches, with: event)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        liftedAt = Date()
        super.touchesCancelled(touches, with: event)
    }

    /// Touch timestamps count seconds since boot.
    private static func date(of timestamp: TimeInterval) -> Date {
        Date(timeIntervalSinceNow: timestamp - ProcessInfo.processInfo.systemUptime)
    }
}
#endif

/// The agent's spoken reply, one sentence per line, highlighted and kept
/// centered as it plays, like synced lyrics.
struct TalkTranscriptPanel: View {
    let text: String
    let spokenCharacters: Int?
    /// Caps the panel's height; it shrinks to fit shorter replies. Infinity fills the space.
    var maxHeight: CGFloat = .infinity
    var font: Font = .body
    @State private var contentHeight: CGFloat = 0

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
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .frame(height: maxHeight.isFinite ? min(contentHeight, maxHeight) : nil)
            .onChange(of: active) { _, index in
                guard let index else { return }
                withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo(index, anchor: .center) }
            }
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
    @State private var showPrivacy = false
    @State private var showTalk = false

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
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            #if os(watchOS)
            if typing {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Saved chat", systemImage: "info.circle") { showPrivacy = true }
                }
            }
            #else
            Button("Talk", systemImage: "waveform") { showTalk = true }
            Button("Saved chat", systemImage: "info.circle") { showPrivacy = true }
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
        .fullScreenCover(isPresented: $showTalk) {
            LiveVoiceView(isPresented: $showTalk, agentLabel: name, suggestedAgentID: agentID, grouped: true)
        }
        #endif
        .onAppear { connect() }
        .onDisappear { chat.close() }
        .onChange(of: LiveVoiceService.shared.conversationAgentID) { previous, next in
            if previous == agentID && next == nil { chat.refreshAfterVoice(agentID: agentID) }
        }
        .onChange(of: node.status) { _, status in
            if status == .connected && phase == .active { connect() }
            if status == .pending || status == .error { chat.fail(node.lastEvent) }
        }
        .onChange(of: phase) { _, state in
            if state == .background { chat.suspend() }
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
                if let failed = chat.failedDraft {
                    Text("Delivery unconfirmed. Check history before sending again.").font(.caption)
                    Text(verbatim: failed).lineLimit(2)
                    HStack {
                        Button(draft.isEmpty ? "Restore draft" : "Append to draft") {
                            draft = draft.isEmpty ? failed : draft + "\n" + failed
                            chat.discardFailedDraft()
                        }
                        Button("Dismiss") { chat.discardFailedDraft() }
                    }
                }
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
                .disabled(!chat.ready || chat.waiting || chat.failedDraft != nil || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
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
        if chat.failedDraft == nil, chat.send(draft) { draft = "" }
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
