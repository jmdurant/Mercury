//
//  LiveVoiceService.swift
//  ClawWatch iOS
//
//  OpenClaw GPT-Live via its Gateway relay (24 kHz PCM16 both ways), or
//  the original custom voice server (16 kHz upload / 24 kHz playback).
//

import Foundation
import AVFoundation
import AgentCore
#if os(watchOS)
import CallKit
#endif

/// Optional Cloudflare Access service-token headers for sockets that sit
/// behind a Cloudflare Tunnel + Access. Credentials sync from the phone via
/// iCloud. When unset, sockets are unchanged — pure-tunnel and LAN keep
/// working with no headers.
enum CloudflareAccess {

    static var clientId: String {
        get { OpenClawNodeService.shared.readSecret("cfAccessClientId", synced: true) }
        set { OpenClawNodeService.shared.saveSecret(newValue, key: "cfAccessClientId", synced: true) }
    }
    static var clientSecret: String {
        get { OpenClawNodeService.shared.readSecret("cfAccessClientSecret", synced: true) }
        set { OpenClawNodeService.shared.saveSecret(newValue, key: "cfAccessClientSecret", synced: true) }
    }
    static var isConfigured: Bool { !clientId.isEmpty && !clientSecret.isEmpty }

    /// A request carrying the Access headers when configured, plain otherwise.
    static func request(_ url: URL) -> URLRequest {
        var req = URLRequest(url: url)
        if isConfigured {
            req.setValue(clientId, forHTTPHeaderField: "CF-Access-Client-Id")
            req.setValue(clientSecret, forHTTPHeaderField: "CF-Access-Client-Secret")
        }
        return req
    }
}

@Observable
final class LiveVoiceService: NSObject {

    enum State: String { case idle, connecting, live, error }
    enum Backend: String, CaseIterable, Identifiable {
        case openClaw, custom
        var id: String { rawValue }
        var label: String { self == .openClaw ? "OpenClaw Talk" : "Custom voice server" }
    }
    enum TalkModel: String, CaseIterable, Identifiable {
        case gateway, subscription, api, local
        var id: String { rawValue }
        var label: String {
            switch self {
            case .gateway: return "Gateway default"
            case .subscription: return "GPT-Live · ChatGPT first"
            case .api: return "GPT-Live · API"
            case .local: return "Local Nemotron (rc-voice)"
            }
        }
        var modelID: String? {
            switch self {
            case .gateway, .local: return nil
            case .subscription: return "gpt-live-1-codex"
            case .api: return "gpt-live-1"
            }
        }
        /// OpenClaw realtime voice provider. Non-OpenAI providers leave agent consults to this app.
        var provider: String {
            self == .local ? "rc-voice" : OpenClawTalkRelay.openAIProvider
        }
        /// The app reads the agent's consult answers from chat events, which need operator.read.
        var scopes: [String] {
            self == .local ? ["operator.talk", "operator.read"] : ["operator.talk"]
        }
        var explanation: String {
            switch self {
            case .gateway: return "Uses OpenClaw’s OpenAI voice settings. With no model set, an API key takes precedence over ChatGPT sign-in."
            case .subscription: return "Uses ChatGPT sign-in on the Gateway first. OpenClaw may fall back to a paid API key when sign-in is unavailable; account access is required."
            case .api: return "Uses an OpenAI Platform API key configured on the Gateway. API usage is billed separately."
            case .local: return "Uses the rc-voice provider on the Gateway: a local Nemotron engine hears and speaks, and your OpenClaw agent answers. Phone calls on that engine take priority. Pairing with a setup code grants the Talk access it needs."
            }
        }
    }

    static let shared = LiveVoiceService()

    #if os(watchOS)
    // A Shortcut can open the controls, but cannot report a physical release.
    var showPushToTalk = false
    #endif
    var state: State = .idle
    var lastError: String?
    var notice: String?
    var activeModel: String = ""
    var userTranscript: String = ""
    var assistantTranscript: String = ""
    var isSpeaking = false
    private(set) var isThinking = false
    private var localLiveEnabled = false
    var filterLocalLive: Bool {
        get { _ = preferencesRevision; return syncedString("filterLocalLive") != "off" }
        set { setSynced(newValue ? "on" : "off", key: "filterLocalLive") }
    }
    /// Seconds of audible reply played this turn; paces the transcript when no word timings exist.
    private var spokenSeconds = 0.0
    private var heardRevision = 0
    #if canImport(Speech)
    private let spokenWords = SpokenWordTracker()
    #endif

    /// How far into `assistantTranscript` playback has reached, in characters, while the agent speaks.
    var spokenCharacters: Int? {
        _ = heardRevision
        guard isSpeaking else { return nil }
        #if canImport(Speech)
        if let words = spokenWords.heardWords {
            return SpokenTranscript.characterOffset(afterWords: words, in: assistantTranscript)
        }
        #endif
        return Int(spokenSeconds * SpokenTranscript.charactersPerSecond)
    }
    private var preferencesRevision = 0
    var backend: Backend {
        get { _ = preferencesRevision; return Backend(rawValue: syncedString("liveVoiceBackend")) ?? .openClaw }
        set { setSynced(newValue.rawValue, key: "liveVoiceBackend") }
    }
    var talkModel: TalkModel {
        get { _ = preferencesRevision; return TalkModel(rawValue: syncedString("liveVoiceTalkModel")) ?? .gateway }
        set { setSynced(newValue.rawValue, key: "liveVoiceTalkModel") }
    }
    private func syncedString(_ key: String) -> String {
        NSUbiquitousKeyValueStore.default.string(forKey: key)
            ?? UserDefaults.standard.string(forKey: key) ?? ""
    }
    private func setSynced(_ value: String, key: String) {
        NSUbiquitousKeyValueStore.default.set(value, forKey: key)
        NSUbiquitousKeyValueStore.default.synchronize()
        UserDefaults.standard.set(value, forKey: key)
        preferencesRevision += 1
    }
    override init() {
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(voiceSettingsChanged),
            name: NSUbiquitousKeyValueStore.didChangeExternallyNotification, object: NSUbiquitousKeyValueStore.default)
        NotificationCenter.default.addObserver(self, selector: #selector(audioInterrupted(_:)),
            name: AVAudioSession.interruptionNotification, object: nil)
    }
    @objc private func voiceSettingsChanged() {
        DispatchQueue.main.async { [weak self] in self?.preferencesRevision += 1 }
    }
    @objc private func audioInterrupted(_ notification: Notification) {
        guard let type = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              type == AVAudioSession.InterruptionType.began.rawValue else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.usesPTTAudioSession, self.state == .live || self.state == .connecting else { return }
            self.fail("Voice was interrupted by another audio session. Tap Talk to reconnect.")
        }
    }
    /// Endpoint syncs from the phone to the watch via the shared iCloud KV
    /// store (set it once on iPhone), with a local mirror for immediacy.
    var endpoint: String {
        get {
            NSUbiquitousKeyValueStore.default.string(forKey: "liveVoiceEndpoint")
                ?? UserDefaults.standard.string(forKey: "liveVoiceEndpoint") ?? ""
        }
        set {
            NSUbiquitousKeyValueStore.default.set(newValue, forKey: "liveVoiceEndpoint")
            NSUbiquitousKeyValueStore.default.synchronize()
            UserDefaults.standard.set(newValue, forKey: "liveVoiceEndpoint")
        }
    }

    /// Off-network voice endpoint (e.g. wss://clawvoice.vr2fit.com) used when
    /// the node connected over its tunnel fallback rather than the LAN. Synced.
    var remoteEndpoint: String {
        get {
            NSUbiquitousKeyValueStore.default.string(forKey: "liveVoiceRemote")
                ?? UserDefaults.standard.string(forKey: "liveVoiceRemote") ?? ""
        }
        set {
            NSUbiquitousKeyValueStore.default.set(newValue, forKey: "liveVoiceRemote")
            NSUbiquitousKeyValueStore.default.synchronize()
            UserDefaults.standard.set(newValue, forKey: "liveVoiceRemote")
        }
    }

    /// The voice server port on the gateway box (single-box default).
    static let voicePort = 8795

    /// The endpoint actually dialed, in priority order:
    /// 1. `endpoint` — an explicit manual override, always wins.
    /// 2. `remoteEndpoint` — when the node connected via its tunnel (away).
    /// 3. derived from the node's gateway host on the voice port (home, one box).
    var effectiveEndpoint: String {
        if !endpoint.isEmpty { return endpoint }
        if OpenClawNodeService.shared.connectedViaRemote, !remoteEndpoint.isEmpty {
            return remoteEndpoint
        }
        return Self.voiceURL(fromGateway: OpenClawNodeService.shared.gatewayURL) ?? ""
    }

    /// Derive the custom server URL from the node's gateway host.
    static func voiceURL(fromGateway gatewayURL: String) -> String? {
        OpenClawVoiceRouting.voiceURL(fromGateway: gatewayURL, port: voicePort)
    }

    private let engine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    // Retained so ARC can't dealloc the session and cancel the task.
    private var ws: WSClient?
    private var relay: OpenClawTalkRelay?
    private var sessionBackend: Backend = .custom
    private var socketTimeout: DispatchWorkItem?
    private var hasCaptureTap = false
    private var captureGeneration = UUID()
    private var usesPTTAudioSession = false
    private var pttAudioActive = false
    private var playbackGeneration = UUID()
    private var queuedAudioBytes = 0
    private var queuedAudibleBuffers = 0
    private var scheduledAudio = 0
    private var playedAudio = 0
    private var playbackMarks: [(name: String, after: Int)] = []
    private var cfHeaders: [(String, String)] {
        CloudflareAccess.isConfigured
            ? [("CF-Access-Client-Id", CloudflareAccess.clientId),
               ("CF-Access-Client-Secret", CloudflareAccess.clientSecret)]
            : []
    }
    private let logger = LoggerService(LiveVoiceService.self)
    // The thinking bell, repeated while Talk connects so the wait isn't silent.
    private var connectChimeRepeat: DispatchWorkItem?
    private var chimeGeneration = UUID()
    private var playingChime = false
    private var recoveringAudio = false

    private var uploadFormat = AVAudioFormat(
        commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!
    private let playbackFormat = AVAudioFormat(
        commonFormat: .pcmFormatInt16, sampleRate: 24000, channels: 1, interleaved: true)!

    /// Auth token for the custom voice server, stored in iCloud Keychain
    /// (synced) with transparent migration from legacy stores.
    var voiceToken: String {
        get {
            KeychainService.migrateSecret(
                key: "liveVoiceToken",
                synchronizable: true,
                legacyRead: {
                    NSUbiquitousKeyValueStore.default.string(forKey: "liveVoiceToken")
                        ?? UserDefaults.standard.string(forKey: "liveVoiceToken")
                },
                legacyScrub: {
                    if NSUbiquitousKeyValueStore.default.object(forKey: "liveVoiceToken") != nil {
                        NSUbiquitousKeyValueStore.default.removeObject(forKey: "liveVoiceToken")
                        NSUbiquitousKeyValueStore.default.synchronize()
                    }
                    UserDefaults.standard.removeObject(forKey: "liveVoiceToken")
                }
            )
        }
        set {
            KeychainService.saveString(newValue, forKey: "liveVoiceToken", synchronizable: true)
            if NSUbiquitousKeyValueStore.default.object(forKey: "liveVoiceToken") != nil {
                NSUbiquitousKeyValueStore.default.removeObject(forKey: "liveVoiceToken")
                NSUbiquitousKeyValueStore.default.synchronize()
            }
            UserDefaults.standard.removeObject(forKey: "liveVoiceToken")
        }
    }

    #if os(watchOS)
    private let deviceParam = "watch"
    #else
    private let deviceParam = "phone"
    #endif

    // MARK: - Agent routing

    /// The agent the global Live Voice button talks to, sent as ?agent=<id>.
    /// Synced from the phone to the watch via iCloud KV.
    var defaultAgentId: String {
        get {
            NSUbiquitousKeyValueStore.default.string(forKey: "liveVoiceDefaultAgent")
                ?? UserDefaults.standard.string(forKey: "liveVoiceDefaultAgent") ?? ""
        }
        set {
            NSUbiquitousKeyValueStore.default.set(newValue, forKey: "liveVoiceDefaultAgent")
            NSUbiquitousKeyValueStore.default.synchronize()
            UserDefaults.standard.set(newValue, forKey: "liveVoiceDefaultAgent")
        }
    }

    /// Per-chat agent ids (assistant chat -> agent id), synced as JSON.
    private func agentMap() -> [String: String] {
        let raw = NSUbiquitousKeyValueStore.default.string(forKey: "liveVoiceAgentMap")
            ?? UserDefaults.standard.string(forKey: "liveVoiceAgentMap") ?? "{}"
        return (try? JSONDecoder().decode([String: String].self, from: Data(raw.utf8))) ?? [:]
    }
    func agentId(forChat chatId: Int64) -> String { agentMap()[String(chatId)] ?? "" }
    func setAgentId(_ id: String, forChat chatId: Int64) {
        var map = agentMap()
        map[String(chatId)] = id
        let raw = String(decoding: (try? JSONEncoder().encode(map)) ?? Data("{}".utf8), as: UTF8.self)
        NSUbiquitousKeyValueStore.default.set(raw, forKey: "liveVoiceAgentMap")
        NSUbiquitousKeyValueStore.default.synchronize()
        UserDefaults.standard.set(raw, forKey: "liveVoiceAgentMap")
    }

    // MARK: - Registered agents (from manually-labeled chats)
    //
    // When the gateway roster (agents.list) isn't available, the picker is built
    // from agents the user has designated by labeling chats. id -> display name.

    private func registeredMap() -> [String: String] {
        let raw = NSUbiquitousKeyValueStore.default.string(forKey: "liveVoiceRegisteredAgents")
            ?? UserDefaults.standard.string(forKey: "liveVoiceRegisteredAgents") ?? "{}"
        return (try? JSONDecoder().decode([String: String].self, from: Data(raw.utf8))) ?? [:]
    }
    /// (id, name) pairs for the picker, sorted by name.
    var registeredAgents: [(id: String, name: String)] {
        registeredMap().map { ($0.key, $0.value) }.sorted { $0.name.lowercased() < $1.name.lowercased() }
    }
    func registerAgent(id: String, name: String) {
        guard !id.isEmpty else { return }
        var map = registeredMap()
        map[id] = name
        let raw = String(decoding: (try? JSONEncoder().encode(map)) ?? Data("{}".utf8), as: UTF8.self)
        NSUbiquitousKeyValueStore.default.set(raw, forKey: "liveVoiceRegisteredAgents")
        NSUbiquitousKeyValueStore.default.synchronize()
        UserDefaults.standard.set(raw, forKey: "liveVoiceRegisteredAgents")
    }
    func unregisterAgent(id: String) {
        var map = registeredMap()
        map[id] = nil
        let raw = String(decoding: (try? JSONEncoder().encode(map)) ?? Data("{}".utf8), as: UTF8.self)
        NSUbiquitousKeyValueStore.default.set(raw, forKey: "liveVoiceRegisteredAgents")
        NSUbiquitousKeyValueStore.default.synchronize()
        UserDefaults.standard.set(raw, forKey: "liveVoiceRegisteredAgents")
    }

    /// A stable agent id derived from a chat title (e.g. "Nurse Claw 🩺" ->
    /// "nurse-claw"), used as the default when labeling a chat as an agent.
    static func defaultAgentId(fromTitle title: String) -> String {
        OpenClawVoiceRouting.defaultAgentId(fromTitle: title)
    }

    /// The agent for the session currently being opened.
    private(set) var activeAgentId: String = ""

    // Auto-stop on silence: ends the session after a stretch with neither the
    // user speaking nor the agent replying (matches how dictation gives up on
    // quiet). Resets on either side making sound, so it won't cut off a reply.
    // Both settings sync phone→watch via iCloud KV.
    var autoStopOnSilence: Bool {
        get {
            let key = backend == .openClaw ? "liveVoiceTalkAutoStop" : "liveVoiceAutoStop"
            return (NSUbiquitousKeyValueStore.default.object(forKey: key) as? Bool)
                ?? (UserDefaults.standard.object(forKey: key) as? Bool) ?? (backend == .custom)
        }
        set {
            let key = backend == .openClaw ? "liveVoiceTalkAutoStop" : "liveVoiceAutoStop"
            NSUbiquitousKeyValueStore.default.set(newValue, forKey: key)
            NSUbiquitousKeyValueStore.default.synchronize()
            UserDefaults.standard.set(newValue, forKey: key)
        }
    }
    /// Seconds of silence before auto-stop (clamped 3…30).
    var silenceTimeout: TimeInterval {
        get {
            let stored = (NSUbiquitousKeyValueStore.default.object(forKey: "liveVoiceSilenceTimeout") as? Double)
                ?? (UserDefaults.standard.object(forKey: "liveVoiceSilenceTimeout") as? Double) ?? 8
            return min(30, max(3, stored))
        }
        set {
            let clamped = min(30, max(3, newValue))
            NSUbiquitousKeyValueStore.default.set(clamped, forKey: "liveVoiceSilenceTimeout")
            NSUbiquitousKeyValueStore.default.synchronize()
            UserDefaults.standard.set(clamped, forKey: "liveVoiceSilenceTimeout")
        }
    }
    private let voiceRMSThreshold: Float = 0.02
    private var lastActivityAt = Date()

    /// Appends ?token=…&device=…&agent=… to the configured base endpoint.
    private func connectURL() -> URL? {
        guard var comps = URLComponents(string: effectiveEndpoint),
              comps.scheme?.hasPrefix("ws") == true else { return nil }
        var items = comps.queryItems ?? []
        if !voiceToken.isEmpty { items.append(URLQueryItem(name: "token", value: voiceToken)) }
        items.append(URLQueryItem(name: "device", value: deviceParam))
        if !activeAgentId.isEmpty { items.append(URLQueryItem(name: "agent", value: activeAgentId)) }
        comps.queryItems = items
        return comps.url
    }

    #if os(watchOS)
    // Keeps the app running when the wrist drops so the live session survives
    // (chained self-care extended runtime sessions — same keeper PTT uses).
    private let runtimeSession = PTTRuntimeSession()
    // watchOS only allows the Talk WebSocket during a CallKit call (TN3135).
    private let talkCall = WatchTalkCall()
    #endif

    // MARK: - Lifecycle

    /// Starts a live session. Pass an agent id to talk to a specific agent
    /// (e.g. from an assistant chat); omit it to use the default agent.
    func start(agentId: String? = nil) {
        startCall(agentID: agentId?.isEmpty == false ? agentId! : defaultAgentId, inConversation: false, holding: false)
    }

    let turn = VoiceTurn()
    private(set) var conversationAgentID: String?
    private(set) var inputMode: ConversationInput = .handsFree
    /// A push-to-talk turn finished before Talk was ready: send it once it is.
    private(set) var sendWhenReady = false
    /// Live opened the mic while Talk is still connecting; what is said is kept
    /// and sent first once it is ready, so the screen can show listening.
    var listeningWhileConnecting: Bool { state == .connecting && hasCaptureTap && inputMode == .handsFree }
    private var earlyLiveAudio = Data()
    /// 12 s of 24 kHz PCM16, inside the relay's 15 s upload queue.
    private static let earlyLiveLimit = 576_000
    private var releaseTimeout: DispatchWorkItem?
    var callActive: Bool { state == .connecting || state == .live }

    func beginConversation(agentID: String, holding: Bool) {
        guard !turn.sending else { return }
        if callActive {
            guard conversationAgentID == agentID, inputMode == .released else { return }
            setInput(holding ? .held : .handsFree)
        } else {
            startCall(agentID: agentID, inConversation: true, holding: holding)
        }
    }

    func releaseHold() {
        guard inputMode == .held else { return }
        if state == .connecting {
            // Recording starts with the audio session, before the slow gateway
            // connection: keep what was said and send it once Talk is ready.
            // With no recording yet there is nothing to send.
            if hasCaptureTap { sendWhenReady = true; detachMicrophone() }
            else { stop() }
        } else if state == .live { setInput(.released) }
    }

    /// Both modes record while Talk connects: push-to-talk into its turn,
    /// Live into earlyLiveAudio, so the user can start talking at once.
    private func startEarlyCapture() {
        guard (inputMode == .held && !sendWhenReady) || (inputMode == .handsFree && !usesPTTAudioSession) else { return }
        try? startCapture()
    }

    private func bufferEarlyLiveAudio(_ data: Data) {
        earlyLiveAudio.append(data)
        let excess = earlyLiveAudio.count - Self.earlyLiveLimit
        if excess > 0 { earlyLiveAudio.removeFirst(excess + excess % 2) }
    }

    private func flushEarlyLiveAudio() {
        let early = earlyLiveAudio
        earlyLiveAudio = Data()
        guard !early.isEmpty else { return }
        TalkConnectTimings.shared.mark("sent \(early.count / 2) early samples")
        // Trimming the oldest samples can leave Data with a nonzero startIndex.
        var offset = early.startIndex
        while offset < early.endIndex {
            let end = min(offset + 9600, early.endIndex)
            let chunk = early.subdata(in: offset..<end)
            if sessionBackend == .openClaw { relay?.appendLiveAudio(chunk) } else { ws?.sendData(chunk) }
            offset = end
        }
    }

    func toggleMute() {
        guard !inputMode.pushToTalk else { return }
        setInput(inputMode == .muted ? .handsFree : .muted)
    }

    private func setInput(_ mode: ConversationInput) {
        guard state == .live, !usesPTTAudioSession, inputMode != mode else { return }
        releaseTimeout?.cancel()
        releaseTimeout = nil
        inputMode = mode
        relay?.setLocalLive(localLiveEnabled && mode == .handsFree)
        if mode == .handsFree && isSpeaking { relay?.playbackResumed() }
        if !mode.captures { turn.updateLevel(0) }
        lastActivityAt = Date()
        if mode.captures {
            do { try startCapture() }
            catch { fail("Could not resume microphone. Try Talk again.") }
        } else {
            detachMicrophone()
            // Leave playback and the same relay running for the agent's answer.
            if mode == .released {
                turn.submit(to: relay) { ws?.sendData($0) }
            } else if let relay { relay.finishInputTurn() }
            else { ws?.sendData(ConversationInput.silence(sampleRate: 16000)) }
            if mode == .released && state == .live { expireReleasedCall() }
        }
    }

    private func expireReleasedCall() {
        let timeout = DispatchWorkItem { [weak self] in
            guard let self, self.state == .live, self.inputMode == .released else { return }
            if self.isSpeaking { self.expireReleasedCall() } else { self.stop() }
        }
        releaseTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 120, execute: timeout)
    }

    private func startCall(agentID: String, inConversation: Bool, holding: Bool) {
        guard !callActive else { return }
        // Teardown deactivates the audio session, a blocking call: skip it when nothing is running.
        if state != .idle { stop() }
        conversationAgentID = inConversation ? agentID : nil
        inputMode = holding ? .held : .handsFree
        activeAgentId = agentID
        prepareVoiceSession()
        usesPTTAudioSession = false
        state = .connecting
        TalkConnectTimings.shared.begin(inConversation ? "conversation" : "talk", holding ? "hold" : "hands-free")
        #if os(watchOS)
        runtimeSession.start()
        #endif
        let generation = captureGeneration
        requestMicrophoneAccess { [weak self] granted in
            guard let self, self.state == .connecting, self.captureGeneration == generation else { return }
            guard granted else { self.fail("Allow microphone access for AgentOnDemand in Settings, then try again."); return }
            TalkConnectTimings.shared.mark("microphone allowed")
            #if os(watchOS)
            self.talkCall.onEnded = { [weak self] in self?.stop() }
            self.talkCall.begin(activated: { [weak self] in
                guard let self, self.state == .connecting, self.captureGeneration == generation else { return }
                TalkConnectTimings.shared.mark("call active")
                do { try self.startTalkAudio() }
                catch { self.fail("Voice audio setup failed: \(error.localizedDescription)"); return }
                self.openVoiceConnection()
            }, failed: { [weak self] reason in
                guard let self, self.state == .connecting, self.captureGeneration == generation else { return }
                self.fail(reason)
            })
            #else
            // Activating the session can block for a moment: keep it off the main thread so the
            // button's pressed and connecting states draw right away.
            DispatchQueue.global(qos: .userInitiated).async {
                let result = Result { try self.configureSession() }
                DispatchQueue.main.async {
                    guard self.state == .connecting, self.captureGeneration == generation else {
                        if self.state == .idle || self.state == .error {
                            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
                        }
                        return
                    }
                    switch result {
                    case .success:
                        TalkConnectTimings.shared.mark("audio ready")
                        do { try self.startTalkAudio() }
                        catch { self.fail("Voice audio setup failed: \(error.localizedDescription)"); return }
                        self.openVoiceConnection()
                    case .failure(let error):
                        self.fail("Voice audio setup failed: \(error.localizedDescription)")
                    }
                }
            }
            #endif
        }
    }

    func stop() {
        tearDown(finalState: .idle)
        lastError = nil
        notice = nil
        usesPTTAudioSession = false
        pttAudioActive = false
    }

    private func fail(_ reason: String) {
        lastError = reason
        TalkConnectTimings.shared.finish("failed: \(reason)")
        tearDown(finalState: .error)
    }

    private func tearDown(finalState: State) {
        stopConnectChime()
        stopObservingAudioChanges()
        localLiveEnabled = false
        isThinking = false
        TalkConnectTimings.shared.finish(finalState == .idle ? "stopped" : "ended")
        turn.reset()
        releaseTimeout?.cancel()
        releaseTimeout = nil
        inputMode = .handsFree
        sendWhenReady = false
        earlyLiveAudio = Data()
        if finalState == .idle { conversationAgentID = nil }
        state = finalState
        socketTimeout?.cancel(); socketTimeout = nil
        stopCapture()
        #if canImport(Speech)
        spokenWords.stop()
        #endif
        ws?.close(); ws = nil
        relay?.close(); relay = nil
        // PushToTalk owns activation/deactivation of its audio session.
        #if os(watchOS)
        // CallKit deactivates the audio session when the call ends.
        talkCall.end()
        runtimeSession.stop()
        #else
        if !usesPTTAudioSession {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        #endif
    }

    private func callConnected() {
        if sendWhenReady {
            sendWhenReady = false
            setInput(.released)
        }
        #if os(watchOS)
        talkCall.connected()
        // The watch may only open the operator socket during the call: load agents now.
        let node = OpenClawNodeService.shared
        if node.agents.isEmpty && node.status == .connected { node.fetchAgents() }
        #endif
    }

    private func detachMicrophone() {
        captureGeneration = UUID()
        if hasCaptureTap {
            engine.inputNode.removeTap(onBus: 0)
            hasCaptureTap = false
        }
    }

    private func stopCapture() {
        detachMicrophone()
        engine.stop()
        playerNode.stop()
        resetPlayback()
    }

    // MARK: - Push to Talk hooks (iOS)
    //
    // PushToTalk (PTChannelManager) owns the audio session, so these open the
    // socket and drive capture without configuring/activating audio here —
    // the framework calls resume/pause via its didActivate/didDeactivate.

    #if os(iOS)
    /// Open the socket for a PTT channel bound to an agent (no audio yet).
    func pttConnect(agentId: String?) {
        guard ws == nil, relay == nil, !callActive else { return }
        conversationAgentID = nil
        self.activeAgentId = (agentId?.isEmpty == false ? agentId! : defaultAgentId)
        prepareVoiceSession()
        usesPTTAudioSession = true
        state = .connecting
        lastActivityAt = Date()
        openVoiceConnection()
    }

    /// Start streaming only when both the socket and the system audio session are ready.
    func pttResumeAudio() {
        pttAudioActive = true
        if ws == nil, relay == nil { pttConnect(agentId: activeAgentId) }
        guard usesPTTAudioSession, state == .live else { return }
        do {
            try startCapture()
            lastActivityAt = Date()
        } catch {
            fail("PTT capture failed: \(error)")
        }
    }

    func pttPauseAudio() {
        pttAudioActive = false
        acknowledgeAllMarks()
        stopCapture()
    }

    func pttDisconnect() {
        stop()
    }

    /// The ephemeral PTT push token — hand to the voice server so it can push
    /// us when the agent has audio (background receive).
    func registerPTTPushToken(_ hex: String) {
        // TODO(server): POST to the voice server's PTT push endpoint.
    }
    #endif

    // MARK: - Backend selection

    private func prepareVoiceSession() {
        lastError = nil; notice = nil
        userTranscript = ""; assistantTranscript = ""; activeModel = ""
        sessionBackend = backend
        uploadFormat = AVAudioFormat(commonFormat: .pcmFormatInt16,
                                     sampleRate: sessionBackend == .openClaw ? 24000 : 16000,
                                     channels: 1, interleaved: true)!
    }

    private func openVoiceConnection() {
        if sessionBackend == .custom {
            guard let url = connectURL() else { fail("Set a valid custom voice endpoint in Agent settings."); return }
            openSocket(url)
            return
        }
        let node = OpenClawNodeService.shared
        TalkConnectTimings.shared.mark("dialing gateway")
        let credential = node.voiceCredential()
        let gatewayIdentity = node.voiceGatewayIdentity
        let selectedModel = talkModel
        localLiveEnabled = selectedModel == .local && filterLocalLive && !usesPTTAudioSession
        let connection = OpenClawTalkRelay(agentId: activeAgentId, model: selectedModel.modelID,
                                           provider: selectedModel.provider,
                                           inConversation: conversationAgentID != nil) { nonce in
            guard let credential else { return nil }
            return node.voiceConnectParameters(nonce: nonce, credential: credential.value, authField: credential.field,
                                               scopes: selectedModel.scopes)
        }
        relay = connection
        connection.setLocalLive(localLiveEnabled && inputMode == .handsFree)
        connection.onThinking = { [weak self, weak connection] active in
            guard let self, let connection, self.relay === connection else { return }
            self.isThinking = active
            self.lastActivityAt = Date()
        }
        connection.onAuthenticated = { token in
            TalkConnectTimings.shared.mark("gateway authenticated")
            node.saveVoiceToken(token, gatewayIdentity: gatewayIdentity)
        }
        connection.onReady = { [weak self, weak connection] contract in
            guard let self, let connection, self.relay === connection, self.state == .connecting else { return }
            self.stopConnectChime()
            TalkConnectTimings.shared.finish("ready")
            do {
                if (!self.usesPTTAudioSession || self.pttAudioActive) && !self.sendWhenReady { try self.startCapture() }
                self.activeModel = contract.model
                self.lastActivityAt = Date()
                self.state = .live
                self.callConnected()
                self.flushEarlyLiveAudio()
                #if canImport(Speech)
                self.spokenWords.onUpdate = { [weak self] in self?.heardRevision += 1 }
                self.spokenWords.start(sourceFormat: self.playbackFormat)
                #endif
            } catch { self.fail("Voice capture failed: \(error.localizedDescription)") }
        }
        connection.onAudio = { [weak self, weak connection] data in
            guard let self, let connection, self.relay === connection, self.state == .live else { return }
            if !self.usesPTTAudioSession || self.pttAudioActive { self.playIncoming(data) }
        }
        connection.onClear = { [weak self, weak connection] in
            guard let self, let connection, self.relay === connection else { return }
            self.clearPlayback()
        }
        connection.onMark = { [weak self, weak connection] name in
            guard let self, let connection, self.relay === connection else { return }
            guard self.playbackMarks.count < 256 else {
                self.fail("Voice playback acknowledgements fell behind. Please reconnect.")
                return
            }
            self.playbackMarks.append((name, self.scheduledAudio))
            self.acknowledgePlayedMarks()
        }
        connection.onTranscript = { [weak self, weak connection] role, text in
            guard let self, let connection, self.relay === connection else { return }
            self.notice = nil
            if role == "user" { self.userTranscript = text }
            if role == "assistant" { self.assistantTranscript = text }
        }
        connection.onError = { [weak self, weak connection] reason in
            guard let self, let connection, self.relay === connection else { return }
            self.fail(reason)
        }
        connection.onNotice = { [weak self, weak connection] message in
            guard let self, let connection, self.relay === connection else { return }
            self.notice = message
        }
        connection.onEnded = { [weak self, weak connection] in
            guard let self, let connection, self.relay === connection else { return }
            if let notice = self.notice { self.fail(notice) }
            else { self.stop() }
        }
        connection.start { [weak self, weak connection] client in
            node.connectVoiceGateway(client, isCurrent: {
                guard let self, let connection else { return false }
                return self.relay === connection && self.state == .connecting
            }, failure: { reason in
                guard let self, let connection, self.relay === connection else { return }
                self.fail(reason)
            })
        }
    }

    // MARK: - Audio

    private func requestMicrophoneAccess(_ completion: @escaping (Bool) -> Void) {
        AVAudioApplication.requestRecordPermission { granted in
            DispatchQueue.main.async { completion(granted) }
        }
    }

    private func configureSession() throws {
        let session = AVAudioSession.sharedInstance()
        #if os(watchOS)
        // watchOS routes to the watch speaker / paired BT automatically;
        // the iOS-only routing options aren't available here.
        try session.setCategory(.playAndRecord, mode: .voiceChat)
        #else
        try session.setCategory(.playAndRecord, mode: .voiceChat,
                                 options: [.defaultToSpeaker, .allowBluetoothHFP])
        #endif
        try session.setActive(true)
    }

    /// Starts the engine (player and mic, no tap) with echo cancellation on.
    /// Every start of Talk audio comes through here, before anything plays.
    /// Echo cancellation (+ noise suppression / AGC) keeps the agent's own
    /// voice out of the mic, which hands-free depends on: its mic stays open
    /// while the agent speaks. It must be set while the engine is stopped,
    /// so an engine somehow running without it is stopped first, and a
    /// failure is reported instead of ignored. Push-to-talk keeps going
    /// without it: its mic is off while the agent speaks.
    private func startAudioEngine() throws {
        let input = engine.inputNode
        if !input.isVoiceProcessingEnabled {
            if engine.isRunning {
                if hasCaptureTap { detachMicrophone() }
                engine.stop()
            }
            do { try input.setVoiceProcessingEnabled(true) }
            catch { TalkConnectTimings.shared.mark("echo cancellation failed: \(error.localizedDescription)") }
        }
        if !input.isVoiceProcessingEnabled && inputMode == .handsFree {
            throw NSError(domain: "ClawWatchVoice", code: 2, userInfo: [NSLocalizedDescriptionKey:
                "Echo cancellation could not be turned on, so Live would hear itself. Use tap-and-send."])
        }
        if playerNode.engine == nil {
            engine.attach(playerNode)
            try engine.connectNode(
                playerNode,
                to: engine.mainMixerNode,
                format: playbackFormat
            )
        }
        guard !engine.isRunning else { return }
        engine.prepare()
        try engine.start()
        try playerNode.playAudio()
    }

    private func startCapture() throws {
        guard !hasCaptureTap, inputMode.captures else { return }
        try startAudioEngine()
        let input = engine.inputNode

        let inputFormat = input.outputFormat(forBus: 0)
        let targetFormat = uploadFormat
        guard let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
            throw NSError(domain: "ClawWatchVoice", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "The microphone audio format is unavailable."])
        }
        captureGeneration = UUID()
        let generation = captureGeneration
        try input.__installTap(
            onBus: 0,
            bufferSize: sessionBackend == .openClaw ? 2048 : 4096,
            format: inputFormat,
            error: ()
        ) { [weak self] buffer, _ in
            self?.sendCaptured(buffer, converter: converter, format: targetFormat, generation: generation)
        }
        hasCaptureTap = true
    }

    /// Talk audio is up before anything plays: engine running with echo
    /// cancellation, then push-to-talk's early recording and the bell.
    private func startTalkAudio() throws {
        try startAudioEngine()
        let session = AVAudioSession.sharedInstance()
        let route = session.currentRoute.outputs.map(\.portType.rawValue).joined(separator: "+")
        TalkConnectTimings.shared.mark("echo cancellation \(engine.inputNode.isVoiceProcessingEnabled ? "on" : "off"), output \(route)")
        startEarlyCapture()
        startConnectChime()
        if sessionBackend == .openClaw && talkModel == .local && filterLocalLive && !usesPTTAudioSession {
            NotificationCenter.default.addObserver(self, selector: #selector(audioConfigurationChanged),
                name: .AVAudioEngineConfigurationChange, object: engine)
        }
    }

    private func stopObservingAudioChanges() {
        NotificationCenter.default.removeObserver(self, name: .AVAudioEngineConfigurationChange, object: engine)
    }

    @objc private func audioConfigurationChanged(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.callActive, self.localLiveEnabled, self.inputMode == .handsFree, !self.engine.isRunning,
                  !self.recoveringAudio else { return }
            self.recoveringAudio = true
            defer { self.recoveringAudio = false }
            self.stopConnectChime()
            self.detachMicrophone()
            self.clearPlayback()
            self.relay?.playbackDrained()
            do {
                try self.startAudioEngine()
                if self.state == .live { try self.startCapture() }
            } catch {
                self.fail("Audio route changed. Try Talk again. \(error.localizedDescription)")
            }
        }
    }

    /// The bell goes through the engine's player, the same path as the agent's
    /// voice: voice processing is already on (startAudioEngine runs first), so
    /// in push-to-talk it is cancelled from the recording, and nothing else
    /// touches the audio hardware before echo cancellation is set up.
    private func startConnectChime() {
        guard connectChimeRepeat == nil else { return }
        playConnectChime()
        scheduleConnectChime()
    }

    private func playConnectChime() {
        guard engine.isRunning, playerNode.engine != nil,
              let buffer = pcmBuffer(from: TalkChime.pcm, format: playbackFormat) else { return }
        let id = UUID()
        chimeGeneration = id
        playingChime = true
        playerNode.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.chimeGeneration == id else { return }
                self.playingChime = false
            }
        }
        if !playerNode.isPlaying { playerNode.play() }
    }

    private func scheduleConnectChime() {
        let repeatChime = DispatchWorkItem { [weak self] in
            guard let self, self.state == .connecting else { return }
            // The repeat fills a silent wait; while the mic records the user can
            // already talk, so it would only play over them.
            if !self.hasCaptureTap { self.playConnectChime() }
            self.scheduleConnectChime()
        }
        connectChimeRepeat = repeatChime
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: repeatChime)
    }

    private func stopConnectChime() {
        connectChimeRepeat?.cancel()
        connectChimeRepeat = nil
    }

    private func sendCaptured(_ buffer: AVAudioPCMBuffer, converter: AVAudioConverter,
                              format: AVAudioFormat, generation: UUID) {
        let level = Double(rms(of: buffer))
        let isSpeaking = level > Double(voiceRMSThreshold)
        guard let converted = convert(buffer, using: converter, to: format),
              let data = pcmData(from: converted) else { return }
        // State and the silence clock are shared with socket callbacks on main.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.inputMode.captures, self.captureGeneration == generation,
                  self.state == .live || self.state == .connecting else { return }
            self.turn.updateLevel(level)
            if self.inputMode == .held {
                switch self.turn.capture(data, rms: level, sampleRate: Int(format.sampleRate)) {
                case .keepListening: break
                case .send: self.releaseHold()
                case .tooLong: self.fail("Recording reached one minute. Try a shorter message.")
                case .noSpeech: self.fail("No speech detected. Tap to try again.")
                }
                return
            }
            if self.autoStopOnSilence {
                if isSpeaking {
                    self.lastActivityAt = Date()
                } else if !self.isSpeaking, !self.isThinking, Date().timeIntervalSince(self.lastActivityAt) > self.silenceTimeout {
                    self.logger.log("Auto-stopping: \(Int(self.silenceTimeout))s of silence")
                    self.stop()
                    return
                }
            }
            if self.localLiveEnabled && self.playingChime { return }
            if self.state == .connecting {
                self.bufferEarlyLiveAudio(data)
                return
            }
            if self.sessionBackend == .openClaw { self.relay?.appendLiveAudio(data) }
            else { self.ws?.sendData(data) }
        }
    }

    /// Root-mean-square level of a capture buffer (0…1), for silence detection.
    private func rms(of buffer: AVAudioPCMBuffer) -> Float {
        let frames = Int(buffer.frameLength)
        guard frames > 0 else { return 0 }
        var sum: Float = 0
        if let ch = buffer.floatChannelData {
            let p = ch[0]
            for i in 0..<frames { sum += p[i] * p[i] }
        } else if let ch = buffer.int16ChannelData {
            let p = ch[0]
            for i in 0..<frames { let v = Float(p[i]) / 32768; sum += v * v }
        } else {
            return 0
        }
        return (sum / Float(frames)).squareRoot()
    }

    /// Open the WebSocket (Network.framework) and wire incoming audio.
    private func openSocket(_ url: URL) {
        let client = WSClient()
        ws = client
        client.onOpen = { [weak self, weak client] in
            guard let self, let client, self.ws === client, self.state == .connecting else { return }
            self.socketTimeout?.cancel(); self.socketTimeout = nil
            do {
                if (!self.usesPTTAudioSession || self.pttAudioActive) && !self.sendWhenReady { try self.startCapture() }
                self.lastActivityAt = Date()
                self.state = .live
                self.callConnected()
                self.flushEarlyLiveAudio()
            } catch {
                self.fail("Voice capture failed: \(error)")
            }
        }
        client.onData = { [weak self, weak client] data in
            guard let self, let client, self.ws === client, self.state == .live else { return }
            if !self.usesPTTAudioSession || self.pttAudioActive { self.playIncoming(data) }
        }
        client.onClose = { [weak self, weak client] reason in
            guard let self, let client, self.ws === client else { return }
            self.fail("Voice socket closed: \(reason ?? "connection closed")")
        }
        client.onWaiting = { [weak self, weak client] reason in
            guard let self, let client, self.ws === client else { return }
            self.fail("Voice connection unavailable: \(reason)")
        }
        let timeout = DispatchWorkItem { [weak self, weak client] in
            guard let self, let client, self.ws === client, self.state == .connecting else { return }
            self.fail("Voice connection timed out")
        }
        socketTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 15, execute: timeout)
        client.connect(url: url, headers: cfHeaders)
    }

    private func playIncoming(_ data: Data) {
        guard data.count.isMultiple(of: 2), let buffer = pcmBuffer(from: data, format: playbackFormat) else { return }
        guard queuedAudioBytes + data.count <= 2_880_000 else {
            fail("Voice playback fell behind. End the call and try again.")
            return
        }
        // GPT-Live can send continuous silent PCM. Only audible output resets silence.
        let audible = rms(of: buffer) > 0.002
        if audible { lastActivityAt = Date(); queuedAudibleBuffers += 1 }
        let seconds = Double(buffer.frameLength) / buffer.format.sampleRate
        #if canImport(Speech)
        let recognizedThrough = spokenWords.feed(buffer)
        #endif
        scheduledAudio += 1
        let sequence = scheduledAudio
        let generation = playbackGeneration
        queuedAudioBytes += data.count
        isSpeaking = queuedAudibleBuffers > 0
        playerNode.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.playbackGeneration == generation else { return }
                self.queuedAudioBytes -= data.count
                self.playedAudio = max(self.playedAudio, sequence)
                if audible { self.queuedAudibleBuffers -= 1; self.lastActivityAt = Date(); self.spokenSeconds += seconds }
                #if canImport(Speech)
                if let recognizedThrough { self.spokenWords.heard(through: recognizedThrough) }
                #endif
                self.heardRevision += 1
                self.isSpeaking = self.queuedAudibleBuffers > 0
                self.acknowledgePlayedMarks()
            }
        }
    }

    private func acknowledgePlayedMarks() {
        if playedAudio >= scheduledAudio { relay?.playbackDrained() }
        let marks = playbackMarks.filter { $0.after <= playedAudio }
        playbackMarks.removeAll { $0.after <= playedAudio }
        for mark in marks { relay?.acknowledgeMark(mark.name) }
    }

    private func acknowledgeAllMarks() {
        for mark in playbackMarks { relay?.acknowledgeMark(mark.name) }
        playbackMarks.removeAll()
    }

    private func resetPlayback() {
        chimeGeneration = UUID()
        playingChime = false
        playbackGeneration = UUID()
        queuedAudioBytes = 0; scheduledAudio = 0; playedAudio = 0
        queuedAudibleBuffers = 0
        playbackMarks.removeAll()
        isSpeaking = false
        spokenSeconds = 0
        #if canImport(Speech)
        spokenWords.newTurn()
        #endif
    }

    private func clearPlayback() {
        playerNode.stop()
        acknowledgeAllMarks()
        resetPlayback()
        if engine.isRunning {
            do { try playerNode.playAudio() }
            catch { fail("Could not resume voice playback.") }
        }
    }

    // MARK: - PCM helpers

    private func convert(_ buffer: AVAudioPCMBuffer, using converter: AVAudioConverter,
                         to format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let ratio = format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 1024
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        var error: NSError?
        var fed = false
        converter.convert(to: out, error: &error) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true
            status.pointee = .haveData
            return buffer
        }
        return error == nil ? out : nil
    }

    private func pcmData(from buffer: AVAudioPCMBuffer) -> Data? {
        guard let ch = buffer.int16ChannelData else { return nil }
        return Data(bytes: ch[0], count: Int(buffer.frameLength) * 2)
    }

    private func pcmBuffer(from data: Data, format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let frames = AVAudioFrameCount(data.count / 2)
        guard frames > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return nil }
        buffer.frameLength = frames
        data.withUnsafeBytes { raw in
            if let base = raw.baseAddress, let dst = buffer.int16ChannelData {
                dst[0].update(from: base.assumingMemoryBound(to: Int16.self), count: Int(frames))
            }
        }
        return buffer
    }
}

#if os(watchOS)
/// An outgoing CallKit call that brackets a Talk session on the watch. watchOS
/// only lets an app open low-level connections (the Talk WebSocket) while it
/// runs a CallKit call, so Talk connects once CallKit activates the audio session.
final class WatchTalkCall: NSObject, CXProviderDelegate {
    private let provider: CXProvider
    private let controller = CXCallController()
    private var callUUID: UUID?
    private var onActivated: (() -> Void)?
    private var onFailed: ((String) -> Void)?
    /// The system or the user ended the call (not a call to end()).
    var onEnded: (() -> Void)?

    override init() {
        let configuration = CXProviderConfiguration()
        configuration.supportedHandleTypes = [.generic]
        provider = CXProvider(configuration: configuration)
        super.init()
        provider.setDelegate(self, queue: .main)
    }

    func begin(activated: @escaping () -> Void, failed: @escaping (String) -> Void) {
        end()
        let uuid = UUID()
        callUUID = uuid
        onActivated = activated
        onFailed = failed
        let action = CXStartCallAction(call: uuid, handle: CXHandle(type: .generic, value: "OpenClaw Talk"))
        controller.request(CXTransaction(action: action)) { [weak self] error in
            guard let error else { return }
            DispatchQueue.main.async {
                guard let self, self.callUUID == uuid else { return }
                let failed = self.onFailed
                self.clear()
                failed?("Could not start the Talk call (CallKit \((error as NSError).code)): \(error.localizedDescription)")
            }
        }
    }

    func connected() {
        guard let uuid = callUUID else { return }
        provider.reportOutgoingCall(with: uuid, connectedAt: nil)
    }

    func end() {
        guard let uuid = callUUID else { return }
        clear()
        controller.request(CXTransaction(action: CXEndCallAction(call: uuid))) { _ in }
    }

    private func clear() {
        callUUID = nil
        onActivated = nil
        onFailed = nil
    }

    func providerDidReset(_ provider: CXProvider) {
        guard callUUID != nil else { return }
        clear()
        onEnded?()
    }

    func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
        guard action.callUUID == callUUID else { action.fail(); return }
        do {
            try AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .voiceChat)
            provider.reportOutgoingCall(with: action.callUUID, startedConnectingAt: nil)
            action.fulfill()
        } catch {
            action.fail()
            let failed = onFailed
            clear()
            failed?("Voice audio setup failed: \(error.localizedDescription)")
        }
    }

    func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        action.fulfill()
        // end() clears callUUID first, so only a call ended elsewhere reports back.
        guard action.callUUID == callUUID else { return }
        clear()
        onEnded?()
    }

    func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
        let activated = onActivated
        onActivated = nil
        activated?()
    }

    func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {}
}
#endif


/// The four-note bell the voice server plays while the agent thinks (rc-voice
/// thinkingChime), made here so it can play before Talk is connected.
enum TalkChime {
    /// Raw PCM16 mono at 24 kHz, the Talk playback format.
    static var pcm: Data { wav.subdata(in: 44..<wav.count) }

    static let wav: Data = {
        let rate = 24_000
        let notes: [Double] = [784, 988, 1175, 1568]
        let noteSamples = Int((Double(rate) * 0.085).rounded())
        let gapSamples = Int((Double(rate) * 0.025).rounded())
        var pcm: [Int16] = []
        pcm.reserveCapacity((noteSamples + gapSamples) * notes.count)
        for freq in notes {
            for i in 0..<noteSamples {
                let t = Double(i) / Double(rate)
                // fast attack, gentle decay; a quiet octave overtone for a bell tone
                let envelope = min(1, Double(i) / (Double(rate) * 0.006)) * exp(-Double(i) / (Double(noteSamples) * 0.45))
                let tone = sin(2 * Double.pi * freq * t) + 0.25 * sin(4 * Double.pi * freq * t)
                pcm.append(Int16((tone * envelope * 0.16 * 32767).rounded()))
            }
            pcm.append(contentsOf: repeatElement(Int16(0), count: gapSamples))
        }
        var data = Data()
        func append32(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        func append16(_ value: UInt16) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        let byteCount = UInt32(pcm.count * 2)
        data.append(contentsOf: Array("RIFF".utf8)); append32(36 + byteCount)
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8)); append32(16); append16(1); append16(1)
        append32(UInt32(rate)); append32(UInt32(rate * 2)); append16(2); append16(16)
        data.append(contentsOf: Array("data".utf8)); append32(byteCount)
        for sample in pcm { withUnsafeBytes(of: sample.littleEndian) { data.append(contentsOf: $0) } }
        return data
    }()
}

#if canImport(Speech)
import Speech

/// Runs the agent's reply audio through on-device speech recognition so Talk
/// can follow it word by word. Times are seconds of audio fed to the recognizer.
final class SpokenWordTracker {
    var onUpdate: (() -> Void)?
    private var generation = 0
    private var task: Task<Void, Never>?
    private var analyzer: SpeechAnalyzer?
    private var input: AsyncStream<AnalyzerInput>.Continuation?
    private var converter: AVAudioConverter?
    private var fedSeconds = 0.0
    private var turnStart = 0.0
    private var heardThrough = 0.0
    private var finalWords: [(start: Double, end: Double)] = []
    private var volatileWords: [(start: Double, end: Double)] = []

    /// Words heard so far this turn, or nil until the recognizer has produced any for it.
    var heardWords: Int? {
        let words = (finalWords + volatileWords).filter { $0.start >= turnStart }
        guard !words.isEmpty else { return nil }
        return words.filter { $0.end <= heardThrough }.count
    }

    func start(sourceFormat: AVAudioFormat) {
        stop()
        let current = generation
        task = Task { [weak self] in
            guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale.current) else { return }
            let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [],
                                                reportingOptions: [.volatileResults, .fastResults],
                                                attributeOptions: [.audioTimeRange])
            guard await AssetInventory.status(forModules: [transcriber]) == .installed else {
                // Fetch the model for a later session; this one follows by elapsed audio.
                if let request = try? await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                    try? await request.downloadAndInstall()
                }
                return
            }
            _ = try? await AssetInventory.reserve(locale: locale)
            guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]),
                  let converter = AVAudioConverter(from: sourceFormat, to: format) else { return }
            let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
            let analyzer = SpeechAnalyzer(modules: [transcriber])
            do { try await analyzer.start(inputSequence: stream) } catch { return }
            let attached = await MainActor.run { () -> Bool in
                guard let self, self.generation == current else { return false }
                self.analyzer = analyzer
                self.input = continuation
                self.converter = converter
                return true
            }
            guard attached else {
                continuation.finish()
                await analyzer.cancelAndFinishNow()
                return
            }
            do {
                for try await result in transcriber.results {
                    let words = Self.words(in: result.text)
                    let rangeEnd = result.range.end.seconds
                    let isFinal = result.isFinal
                    await MainActor.run {
                        self?.record(words, rangeEnd: rangeEnd, isFinal: isFinal, generation: current)
                    }
                }
            } catch {}
        }
    }

    /// Queues a reply buffer for recognition and returns where it ends on the recognizer's timeline.
    func feed(_ buffer: AVAudioPCMBuffer) -> Double? {
        guard let input, let converter else { return nil }
        // The converter may hold back a few frames; they come out with the next buffer.
        if let converted = convert(buffer, with: converter) { input.yield(AnalyzerInput(buffer: converted)) }
        fedSeconds += Double(buffer.frameLength) / buffer.format.sampleRate
        return fedSeconds
    }

    func heard(through seconds: Double) {
        heardThrough = max(heardThrough, seconds)
    }

    /// Cleared or replaced replies were fed but never heard: count only audio fed from here.
    func newTurn() {
        turnStart = fedSeconds
        heardThrough = fedSeconds
        finalWords.removeAll { $0.end <= turnStart }
        volatileWords.removeAll { $0.end <= turnStart }
    }

    func stop() {
        generation += 1
        task?.cancel(); task = nil
        input?.finish(); input = nil
        if let analyzer { Task { await analyzer.cancelAndFinishNow() } }
        analyzer = nil
        converter = nil
        fedSeconds = 0; turnStart = 0; heardThrough = 0
        finalWords.removeAll()
        volatileWords.removeAll()
    }

    private func record(_ words: [(start: Double, end: Double)], rangeEnd: Double, isFinal: Bool, generation: Int) {
        guard generation == self.generation else { return }
        if isFinal {
            finalWords += words
            volatileWords.removeAll { $0.start < rangeEnd }
        } else {
            volatileWords = words
        }
        onUpdate?()
    }

    private static func words(in text: AttributedString) -> [(start: Double, end: Double)] {
        var words: [(start: Double, end: Double)] = []
        for run in text.runs {
            guard let range = run[AttributeScopes.SpeechAttributes.TimeRangeAttribute.self] else { continue }
            let count = SpokenTranscript.wordCount(String(text[run.range].characters))
            words += Array(repeating: (start: range.start.seconds, end: range.end.seconds), count: count)
        }
        return words
    }

    private func convert(_ buffer: AVAudioPCMBuffer, with converter: AVAudioConverter) -> AVAudioPCMBuffer? {
        let ratio = converter.outputFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 1024
        guard let out = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: capacity) else { return nil }
        var error: NSError?
        var fed = false
        converter.convert(to: out, error: &error) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true
            status.pointee = .haveData
            return buffer
        }
        return error == nil && out.frameLength > 0 ? out : nil
    }
}
#endif
