import Foundation
import Observation
import SkipFuse
import AgentCore
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

struct TelegramChatRow: Identifiable, Hashable, Codable {
    let id: Int64
    let title: String
    let subtitle: String
    let unread: Int
    let date: Int
}

struct TelegramMessageRow: Identifiable, Hashable, Codable {
    let id: Int64
    let chatId: Int64
    let text: String
    let date: Int
    let isOutgoing: Bool
}

enum TelegramAuthState: String {
    case idle, needsCredentials, connecting, waitPhone, waitCode, waitPassword, ready, loggingOut
}

struct DiscoveredGateway: Identifiable, Hashable {
    let id: String
    let name: String
    let url: String
    let tls: Bool
}

struct OpenClawAgent: Identifiable, Hashable {
    let id: String
    let name: String
}

enum NodeStatus: String {
    case idle, connecting, pending, connected, error
}

enum VoiceState: String {
    case idle, connecting, live, error
}

enum VoiceBackend: String, CaseIterable, Identifiable {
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
    var provider: String { self == .local ? "rc-voice" : OpenClawTalkRelay.openAIProvider }
    /// The app reads the agent's consult answers from chat events, which need operator.read.
    var scopes: [String] { self == .local ? ["operator.talk", "operator.read"] : ["operator.talk"] }
    var explanation: String {
        switch self {
        case .gateway: return "Uses OpenClaw’s configured OpenAI voice defaults."
        case .subscription: return "Uses ChatGPT sign-in on the Gateway first, falling back to an API key if needed."
        case .api: return "Uses an OpenAI Platform API key configured on the Gateway."
        case .local: return "Uses the rc-voice provider on the Gateway: a local Nemotron engine hears and speaks, and your OpenClaw agent answers. Needs Talk read access, so the Gateway asks you to approve this device again."
        }
    }
}

@MainActor
@Observable
final class AppViewModel {
    static let shared = AppViewModel()

    // MARK: - Persisted Settings (mirrored for reactive SwiftUI bindings)
    var gatewayURL: String { didSet { UserDefaults.standard.set(gatewayURL, forKey: "ocGatewayURL") } }
    var remoteURL: String { didSet { UserDefaults.standard.set(remoteURL, forKey: "ocRemoteURL") } }
    var deviceName: String { didSet { UserDefaults.standard.set(deviceName, forKey: "ocDeviceName") } }
    var isAutoConnect: Bool { didSet { UserDefaults.standard.set(isAutoConnect, forKey: "ocAutoConnect") } }

    var gatewayToken: String { didSet { PlatformSecrets.save("ocGatewayToken", value: gatewayToken) } }
    var cfClientId: String { didSet { UserDefaults.standard.set(cfClientId, forKey: "cfAccessClientId") } }
    var cfClientSecret: String { didSet { PlatformSecrets.save("cfAccessClientSecret", value: cfClientSecret) } }

    var voiceBackend: VoiceBackend { didSet { UserDefaults.standard.set(voiceBackend.rawValue, forKey: "liveVoiceBackend") } }
    var talkModel: TalkModel { didSet { UserDefaults.standard.set(talkModel.rawValue, forKey: "liveVoiceTalkModel") } }
    var defaultAgentId: String { didSet { UserDefaults.standard.set(defaultAgentId, forKey: "liveVoiceDefaultAgent") } }
    var customVoiceEndpoint: String { didSet { UserDefaults.standard.set(customVoiceEndpoint, forKey: "liveVoiceEndpoint") } }
    var customRemoteVoiceEndpoint: String { didSet { UserDefaults.standard.set(customRemoteVoiceEndpoint, forKey: "liveVoiceRemote") } }
    var customVoiceToken: String { didSet { PlatformSecrets.save("liveVoiceToken", value: customVoiceToken) } }
    var autoStopOnSilence: Bool { didSet { UserDefaults.standard.set(autoStopOnSilence, forKey: "liveVoiceAutoStop") } }
    var silenceTimeout: Double { didSet { UserDefaults.standard.set(min(30, max(3, silenceTimeout)), forKey: "liveVoiceSilenceTimeout") } }
    var commandToken: String { didSet { PlatformSecrets.save("agentToken", value: commandToken) } }
    var telegramApiIdOverride: String { didSet { UserDefaults.standard.set(telegramApiIdOverride, forKey: "tgApiId") } }
    var telegramApiHashOverride: String { didSet { PlatformSecrets.save("tgApiHash", value: telegramApiHashOverride) } }

    // MARK: - Navigation & Tab Selection
    var voiceTabRequest = 0

    // MARK: - Telegram (TDLib) Runtime State
    var telegramAuthState: TelegramAuthState = .idle
    var telegramError: String?
    var telegramChats: [TelegramChatRow] = []
    var isLoadingChats: Bool = false
    var activeChatId: Int64?
    var activeChatMessages: [TelegramMessageRow] = []
    var pinnedChatIds: Set<Int64> = []
    var assistantChatIds: Set<Int64> = []

    // MARK: - Consent & Audit
    var consentRevision: Int = 0
    var auditLog: [String] = []

    // MARK: - Node Runtime State
    var nodeStatus: NodeStatus = .idle
    var nodeLastEvent: String = ""
    var connectedViaRemote: Bool = false
    var agents: [OpenClawAgent] = []
    var agentsDefaultId: String = ""
    var discoveredGateways: [DiscoveredGateway] = []
    var isDiscovering: Bool = false

    // MARK: - Live Voice Runtime State
    var voiceState: VoiceState = .idle
    var voiceLastError: String?
    var voiceNotice: String?
    var activeVoiceModel: String = ""
    var userTranscript: String = ""
    var assistantTranscript: String = ""
    var isAgentSpeaking: Bool = false

    // MARK: - Private Transport & Protocol State
    private let protocolVersion = 4
    // The node connection identifies as the official Android client so a setup
    // code's bootstrap also hands off the operator grant (see the iOS node).
    private let clientId = "openclaw-android"
    private let operatorClientId = "openclaw-android"
    private let platformName = "android"
    private let deviceFamilyName = "android"
    private let nodeCommands = [
        "battery.get", "location.get", "health.snapshot", "device.info",
        "heart.get", "steps.get", "sleep.get", "calendar.get", "system.notify",
    ]
    private var telegramStarted = false
    private var chatsRefreshWork: DispatchWorkItem?

    private var nodeWS: PlatformWebSocket?
    private var operatorWS: PlatformWebSocket?
    private var activeNodeURL: URL?
    private var shouldReconnect = false
    private var reconnectAttempts = 0
    private var pendingRetries = 0
    private var connectionGeneration = UUID()
    private var retryWork: DispatchWorkItem?
    private var connectTimeoutWork: DispatchWorkItem?
    private var gotChallenge = false
    private var bootstrapping = false
    let chat = OpenClawChat()
    struct ChatState {
        var messages: [OpenClawChat.Message] = []
        var reply = ""
        var ready = false
        var waiting = false
        var error: String?
        var failedDraft: String?
    }
    private(set) var chatState = ChatState()

    private var voiceRelay: OpenClawTalkRelay?
    private var customVoiceWS: PlatformWebSocket?
    private var voiceTimeoutWork: DispatchWorkItem?
    private var scheduledAudio = 0
    private var playedAudio = 0
    private var playbackMarks: [(name: String, after: Int)] = []
    private var lastVoiceActivityAt = Date()
    private var rateTimestamps: [Double] = []

    private var bootstrapToken: String {
        get { PlatformSecrets.load("ocBootstrapToken") }
        set { PlatformSecrets.save("ocBootstrapToken", value: newValue) }
    }
    private var deviceToken: String {
        get { PlatformSecrets.load("ocDeviceToken") }
        set { PlatformSecrets.save("ocDeviceToken", value: newValue) }
    }

    private var sessionId: String {
        if let existing = UserDefaults.standard.string(forKey: "agentSessionId"), !existing.isEmpty {
            return existing
        }
        let fresh = UUID().uuidString
        UserDefaults.standard.set(fresh, forKey: "agentSessionId")
        return fresh
    }

    private var cfHeaders: [(String, String)] {
        (!cfClientId.isEmpty && !cfClientSecret.isEmpty)
            ? [("CF-Access-Client-Id", cfClientId), ("CF-Access-Client-Secret", cfClientSecret)]
            : []
    }

    private init() {
        let d = UserDefaults.standard
        gatewayURL = d.string(forKey: "ocGatewayURL") ?? ""
        remoteURL = d.string(forKey: "ocRemoteURL") ?? ""
        let defaultName = "AgentOnDemand (\(PlatformSensors.deviceModel()))"
        deviceName = d.string(forKey: "ocDeviceName") ?? defaultName
        isAutoConnect = d.bool(forKey: "ocAutoConnect")
        gatewayToken = PlatformSecrets.load("ocGatewayToken")
        cfClientId = d.string(forKey: "cfAccessClientId") ?? ""
        cfClientSecret = PlatformSecrets.load("cfAccessClientSecret")
        voiceBackend = VoiceBackend(rawValue: d.string(forKey: "liveVoiceBackend") ?? "") ?? .openClaw
        talkModel = TalkModel(rawValue: d.string(forKey: "liveVoiceTalkModel") ?? "") ?? .gateway
        defaultAgentId = d.string(forKey: "liveVoiceDefaultAgent") ?? ""
        customVoiceEndpoint = d.string(forKey: "liveVoiceEndpoint") ?? ""
        customRemoteVoiceEndpoint = d.string(forKey: "liveVoiceRemote") ?? ""
        customVoiceToken = PlatformSecrets.load("liveVoiceToken")
        autoStopOnSilence = d.bool(forKey: "liveVoiceAutoStop")
        let storedTimeout = d.double(forKey: "liveVoiceSilenceTimeout")
        silenceTimeout = storedTimeout >= 3 ? min(30, storedTimeout) : 8
        commandToken = PlatformSecrets.load("agentToken")
        telegramApiIdOverride = d.string(forKey: "tgApiId") ?? ""
        telegramApiHashOverride = PlatformSecrets.load("tgApiHash")
        pinnedChatIds = Set(Self.loadInt64Array(forKey: "pinnedChatIds"))
        assistantChatIds = Set(Self.loadInt64Array(forKey: "assistantChatIds"))
        auditLog = Self.loadStringArray(forKey: "agentAuditLog").reversed()
        observeChat()
    }

    // AgentCore uses standard Swift Observation. Publish its snapshot from
    // this SkipFuse observable so Compose can also track streaming updates.
    private func observeChat() {
        chatState = withObservationTracking {
            ChatState(messages: chat.messages, reply: chat.reply, ready: chat.ready,
                      waiting: chat.waiting, error: chat.error, failedDraft: chat.failedDraft)
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeChat() }
        }
    }

    // MARK: - Consent & Audit

    private static func loadInt64Array(forKey key: String) -> [Int64] {
        guard let raw = UserDefaults.standard.string(forKey: key),
              let data = raw.data(using: .utf8),
              let arr = try? JSONDecoder().decode([Int64].self, from: data) else {
            return []
        }
        return arr
    }

    private static func saveInt64Array(_ items: [Int64], forKey key: String) {
        if let data = try? JSONEncoder().encode(items),
           let raw = String(data: data, encoding: .utf8) {
            UserDefaults.standard.set(raw, forKey: key)
        }
    }

    private static func loadStringArray(forKey key: String) -> [String] {
        guard let raw = UserDefaults.standard.string(forKey: key),
              let data = raw.data(using: .utf8),
              let arr = try? JSONDecoder().decode([String].self, from: data) else {
            return []
        }
        return arr
    }

    private static func saveStringArray(_ items: [String], forKey key: String) {
        if let data = try? JSONEncoder().encode(items),
           let raw = String(data: data, encoding: .utf8) {
            UserDefaults.standard.set(raw, forKey: key)
        }
    }

    func isConsented(_ consent: AgentConsent) -> Bool {
        _ = consentRevision
        guard UserDefaults.standard.string(forKey: "agentConsent") != nil else { return true }
        return Self.loadStringArray(forKey: "agentConsent").contains(consent.rawValue)
    }

    func setConsent(_ consent: AgentConsent, _ enabled: Bool) {
        let initial = UserDefaults.standard.string(forKey: "agentConsent") != nil
            ? Self.loadStringArray(forKey: "agentConsent")
            : AgentConsent.allCases.map(\.rawValue)
        var set = Set(initial)
        if enabled { set.insert(consent.rawValue) } else { set.remove(consent.rawValue) }
        Self.saveStringArray(Array(set), forKey: "agentConsent")
        consentRevision += 1
    }

    func clearAuditLog() {
        UserDefaults.standard.removeObject(forKey: "agentAuditLog")
        auditLog = []
    }

    private func recordAudit(_ entry: String) {
        var stored = Self.loadStringArray(forKey: "agentAuditLog")
        let ts = ISO8601DateFormatter().string(from: Date())
        stored.append("\(ts)  \(entry)")
        if stored.count > 200 { stored.removeFirst(stored.count - 200) }
        Self.saveStringArray(stored, forKey: "agentAuditLog")
        auditLog = stored.reversed()
    }

    private func allowRateLimitedRequest(limitPerMinute: Int = 30) -> Bool {
        let now = Date().timeIntervalSince1970
        rateTimestamps = rateTimestamps.filter { now - $0 < 60 }
        guard rateTimestamps.count < limitPerMinute else { return false }
        rateTimestamps.append(now)
        return true
    }

    // MARK: - Identity (Ed25519 in Encrypted Prefs)

    private struct Identity {
        let privateKey: Curve25519.Signing.PrivateKey
        let deviceId: String
    }

    private func loadOrCreateIdentity() -> Identity {
        let stored = PlatformSecrets.load("ocNodePrivateKey")
        if let raw = Data(base64Encoded: stored),
           let pk = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) {
            return Identity(privateKey: pk, deviceId: OpenClawSigning.deviceId(for: pk.publicKey))
        }
        let pk = Curve25519.Signing.PrivateKey()
        PlatformSecrets.save("ocNodePrivateKey", value: pk.rawRepresentation.base64EncodedString())
        return Identity(privateKey: pk, deviceId: OpenClawSigning.deviceId(for: pk.publicKey))
    }

    // MARK: - Setup Code & Discovery

    private func replaceConnection(changed: Bool) {
        stopNode(disableAutoConnect: false)
        stopVoice()
        activeNodeURL = nil
        connectedViaRemote = false
        agents = []
        agentsDefaultId = ""
        PlatformSecrets.delete("ocOperatorGrant")
        PlatformSecrets.delete("ocTalkDeviceToken")
        bootstrapToken = ""
        deviceToken = ""
        if changed {
            remoteURL = ""
            gatewayToken = ""
            cfClientId = ""
            cfClientSecret = ""
            defaultAgentId = ""
        }
    }

    @discardableResult
    func applySetupCode(_ raw: String) -> Bool {
        guard let decoded = OpenClawSetupCode.decode(raw) else {
            nodeLastEvent = "Use a fresh code from openclaw qr with a local or secure gateway URL."
            return false
        }
        replaceConnection(changed: decoded.url != gatewayURL && decoded.url != remoteURL)
        if decoded.url != remoteURL { gatewayURL = decoded.url }
        bootstrapToken = decoded.bootstrapToken
        guard bootstrapToken == decoded.bootstrapToken else {
            nodeLastEvent = "Could not save the setup code."
            return false
        }
        startNode()
        return true
    }

    func configureGateway(primary: String, remote: String, token: String, clientID: String, secret: String) -> Bool {
        guard !primary.isEmpty || !remote.isEmpty,
              primary.isEmpty || OpenClawNetworkPolicy.gatewayURL(primary) != nil,
              remote.isEmpty || OpenClawNetworkPolicy.gatewayURL(remote, remote: true) != nil,
              clientID.isEmpty == secret.isEmpty else { return false }
        if primary != gatewayURL || remote != remoteURL {
            replaceConnection(changed: true)
        } else {
            stopNode(disableAutoConnect: false)
            if token != gatewayToken { resetVoiceAccess() }
        }
        gatewayURL = primary
        remoteURL = remote
        gatewayToken = token
        cfClientId = clientID
        cfClientSecret = secret
        startNode()
        return true
    }

    func toggleDiscovery() {
        if isDiscovering {
            PlatformSensors.stopGatewayDiscovery()
            isDiscovering = false
        } else {
            discoveredGateways = []
            isDiscovering = true
            PlatformSensors.startGatewayDiscovery { [weak self] name, url, tls in
                Task { @MainActor in
                    guard let self else { return }
                    let gw = DiscoveredGateway(id: "\(name)|\(url)", name: name, url: url, tls: tls)
                    if !self.discoveredGateways.contains(gw) {
                        self.discoveredGateways.append(gw)
                    }
                }
            }
        }
    }

    func requestPermissions() {
        PlatformSensors.requestPermissions()
    }

    func scanSetupQR() {
        PlatformSensors.scanQRCode { [weak self] raw in
            Task { @MainActor in
                guard let self, !raw.isEmpty else { return }
                if raw.hasPrefix("ERR:") {
                    self.nodeLastEvent = String(raw.dropFirst(4))
                } else { self.applySetupCode(raw) }
            }
        }
    }

    // MARK: - Telegram (TDLib) & Assistant #-Commands

    var effectiveTelegramApiId: Int {
        if let override = Int(telegramApiIdOverride.trimmingCharacters(in: .whitespaces)), override > 0 {
            return override
        }
        return PlatformSensors.defaultTelegramApiId()
    }

    var effectiveTelegramApiHash: String {
        let override = telegramApiHashOverride.trimmingCharacters(in: .whitespaces)
        if !override.isEmpty { return override }
        return PlatformSensors.defaultTelegramApiHash()
    }

    func startTelegram() {
        if !telegramStarted {
            telegramStarted = true
            PlatformTelegram.setEventHandler { [weak self] kind, payload in
                Task { @MainActor in
                    self?.handleTelegramEvent(kind: kind, payload: payload)
                }
            }
        }
        telegramError = nil
        let apiId = effectiveTelegramApiId
        let apiHash = effectiveTelegramApiHash
        guard apiId > 0, !apiHash.isEmpty else {
            telegramAuthState = .needsCredentials
            return
        }
        telegramAuthState = .connecting
        PlatformTelegram.start(apiId: apiId, apiHash: apiHash)
    }

    func submitTelegramPhone(_ phone: String) {
        telegramError = nil
        PlatformTelegram.submitPhone(phone)
    }

    func submitTelegramCode(_ code: String) {
        telegramError = nil
        PlatformTelegram.submitCode(code)
    }

    func submitTelegramPassword(_ password: String) {
        telegramError = nil
        PlatformTelegram.submitPassword(password)
    }

    func logOutTelegram() {
        telegramError = nil
        telegramChats = []
        activeChatMessages = []
        PlatformTelegram.logOut()
    }

    func refreshTelegramChats() {
        guard telegramAuthState == .ready else { return }
        isLoadingChats = true
        PlatformTelegram.loadChats(limit: 50) { [weak self] json in
            Task { @MainActor in
                guard let self else { return }
                self.isLoadingChats = false
                guard let data = json.data(using: .utf8),
                      let rows = try? JSONDecoder().decode([TelegramChatRow].self, from: data) else { return }
                self.telegramChats = rows.sorted { $0.date > $1.date }
            }
        }
    }

    func openTelegramChat(_ chatId: Int64) {
        activeChatId = chatId
        activeChatMessages = []
        PlatformTelegram.openChat(chatId)
        PlatformTelegram.loadHistory(chatId: chatId, limit: 40) { [weak self] json in
            Task { @MainActor in
                guard let self, self.activeChatId == chatId,
                      let data = json.data(using: .utf8),
                      let rows = try? JSONDecoder().decode([TelegramMessageRow].self, from: data) else { return }
                self.activeChatMessages = rows
                if let last = rows.last {
                    PlatformTelegram.markRead(chatId: chatId, messageId: last.id)
                }
            }
        }
    }

    func closeTelegramChat() {
        if let chatId = activeChatId {
            PlatformTelegram.closeChat(chatId)
        }
        activeChatId = nil
        activeChatMessages = []
    }

    func sendTelegramMessage(_ text: String, to chatId: Int64) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        PlatformTelegram.sendText(chatId: chatId, text: trimmed)
    }

    func togglePinChat(_ chatId: Int64) {
        if pinnedChatIds.contains(chatId) { pinnedChatIds.remove(chatId) }
        else { pinnedChatIds.insert(chatId) }
        Self.saveInt64Array(Array(pinnedChatIds), forKey: "pinnedChatIds")
    }

    func toggleAssistantChat(_ chatId: Int64) {
        if assistantChatIds.contains(chatId) { assistantChatIds.remove(chatId) }
        else { assistantChatIds.insert(chatId) }
        Self.saveInt64Array(Array(assistantChatIds), forKey: "assistantChatIds")
    }

    func startLiveVoiceForChat(_ chat: TelegramChatRow) {
        let normTitle = OpenClawVoiceRouting.normalizeName(chat.title)
        if let matched = agents.first(where: { OpenClawVoiceRouting.normalizeName($0.name) == normTitle }) {
            defaultAgentId = matched.id
        } else {
            let slug = OpenClawVoiceRouting.defaultAgentId(fromTitle: chat.title)
            if !slug.isEmpty { defaultAgentId = slug }
        }
        voiceTabRequest += 1
        startVoice()
    }

    private func scheduleChatsRefresh() {
        chatsRefreshWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in self?.refreshTelegramChats() }
        }
        chatsRefreshWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    private func handleTelegramEvent(kind: String, payload: String) {
        switch kind {
        case "auth":
            switch payload {
            case "needs_credentials": telegramAuthState = .needsCredentials
            case "connecting": telegramAuthState = .connecting
            case "wait_phone": telegramAuthState = .waitPhone
            case "wait_code": telegramAuthState = .waitCode
            case "wait_password": telegramAuthState = .waitPassword
            case "ready":
                telegramAuthState = .ready
                telegramError = nil
                scheduleChatsRefresh()
            case "logging_out": telegramAuthState = .loggingOut
            default: telegramAuthState = .idle
            }
        case "error":
            telegramError = payload
        case "chats_dirty":
            if telegramAuthState == .ready { scheduleChatsRefresh() }
        case "new_message":
            guard let data = payload.data(using: .utf8),
                  let msg = try? JSONDecoder().decode(TelegramMessageRow.self, from: data) else { return }
            if activeChatId == msg.chatId {
                if let idx = activeChatMessages.firstIndex(where: { $0.id == msg.id }) {
                    activeChatMessages[idx] = msg
                } else {
                    activeChatMessages.append(msg)
                }
                PlatformTelegram.markRead(chatId: msg.chatId, messageId: msg.id)
            }
            if !msg.isOutgoing, assistantChatIds.contains(msg.chatId) {
                handleAssistantTelegramCommand(msg)
            }
        case "message_content":
            guard let data = payload.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let chatId = (obj["chatId"] as? NSNumber)?.int64Value,
                  let messageId = (obj["messageId"] as? NSNumber)?.int64Value,
                  let text = obj["text"] as? String,
                  activeChatId == chatId,
                  let idx = activeChatMessages.firstIndex(where: { $0.id == messageId }) else { return }
            let old = activeChatMessages[idx]
            activeChatMessages[idx] = TelegramMessageRow(
                id: old.id, chatId: old.chatId, text: text, date: old.date, isOutgoing: old.isOutgoing
            )
        case "delete_messages":
            guard let data = payload.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let chatId = (obj["chatId"] as? NSNumber)?.int64Value,
                  let ids = (obj["messageIds"] as? [NSNumber])?.map({ $0.int64Value }),
                  activeChatId == chatId else { return }
            let deleted = Set(ids)
            activeChatMessages.removeAll { deleted.contains($0.id) }
        default:
            break
        }
    }

    private func handleAssistantTelegramCommand(_ message: TelegramMessageRow) {
        var rawText = message.text
        if !commandToken.isEmpty {
            let prefix = "#\(commandToken) "
            guard rawText.hasPrefix(prefix) else { return }
            rawText = "#" + rawText.dropFirst(prefix.count)
        }
        let text = rawText.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix("#") else { return }

        // Mark silent command read immediately
        PlatformTelegram.markRead(chatId: message.chatId, messageId: message.id)

        guard allowRateLimitedRequest() else {
            PlatformTelegram.sendText(chatId: message.chatId, text: "Rate limit reached, try again shortly")
            return
        }
        recordAudit("tg: " + String(text.prefix { !$0.isWhitespace }.prefix(40)))
        let required = AgentTrustPolicy.requiredConsents(for: text)
        if let denial = AgentTrustPolicy.consentDenial(requiring: required, isConsented: isConsented) {
            PlatformTelegram.sendText(chatId: message.chatId, text: denial)
            return
        }

        let response: String?
        if text == "#json" {
            response = PlatformSensors.healthJsonSnapshot()
        } else if text == "#session" || text == "#whoami" {
            response = "session: \(sessionId)"
        } else if text == "#capabilities" || text == "#caps" {
            response = """
            {"platform":"android","health_connect":\(PlatformSensors.isHealthConnectAvailable()),"commands":["#json","#status","#capabilities","#session","#heart","#steps","#sleep","#calendar","#location","#battery","#open","#alert","#notify","#help"]}
            """
        } else if text == "#status" || text == "#full" || text == "#dump" {
            var parts: [String] = []
            if let hr = PlatformSensors.latestHeartRateBpm() { parts.append("Heart rate: \(hr) bpm") }
            if let steps = PlatformSensors.todaySteps() { parts.append("Steps today: \(steps)") }
            if let sleep = PlatformSensors.sleepSummary() { parts.append(sleep) }
            if let cal = PlatformSensors.calendarSummary() { parts.append(cal) }
            if let loc = PlatformSensors.lastKnownLocation() { parts.append(String(format: "Location: %.4f, %.4f", loc.lat, loc.lon)) }
            if let bat = PlatformSensors.batterySummary() { parts.append(bat) }
            response = parts.isEmpty ? "No sensor data available" : parts.joined(separator: "\n")
        } else if text == "#heart" || text == "#hr" || text == "#heartrate" {
            response = PlatformSensors.latestHeartRateBpm().map { "Heart rate: \($0) bpm" }
        } else if text == "#steps" {
            response = PlatformSensors.todaySteps().map { "Steps today: \($0)" }
        } else if text == "#sleep" {
            response = PlatformSensors.sleepSummary()
        } else if text == "#calendar" || text == "#cal" {
            response = PlatformSensors.calendarSummary() ?? "No upcoming events"
        } else if text == "#location" || text == "#loc" {
            response = PlatformSensors.lastKnownLocation().map { String(format: "Location: %.4f, %.4f", $0.lat, $0.lon) }
        } else if text == "#battery" || text == "#bat" {
            response = PlatformSensors.batterySummary()
        } else if text.hasPrefix("#open ") {
            let raw = String(rawText.dropFirst(6)).trimmingCharacters(in: .whitespaces)
            if let url = AgentTrustPolicy.allowedOpenURL(raw) {
                _ = PlatformSensors.openExternalURL(url.absoluteString)
                response = "Opening \(url.absoluteString)"
            } else {
                response = "Only http:// and https:// URLs are allowed"
            }
        } else if text.hasPrefix("#alert ") {
            let body = String(rawText.dropFirst(7)).trimmingCharacters(in: .whitespaces)
            response = PlatformSensors.postNotification(title: "Agent Alert", body: body, critical: true) ? nil : "Android notifications are disabled or unavailable."
        } else if text.hasPrefix("#notify ") {
            let body = String(rawText.dropFirst(8)).trimmingCharacters(in: .whitespaces)
            response = PlatformSensors.postNotification(title: "Agent", body: body, critical: false) ? nil : "Android notifications are disabled or unavailable."
        } else if text == "#help" {
            response = """
            Available Android commands:
            #status #json #capabilities #session
            #heart #steps #sleep #calendar #location #battery
            #open <https://url> #alert <text> #notify <text>
            """
        } else {
            response = nil
        }

        if let response, !response.isEmpty {
            PlatformTelegram.sendText(chatId: message.chatId, text: response)
        }
    }

    // MARK: - OpenClaw Node Lifecycle

    private var activeNodeCredential: String {
        if !deviceToken.isEmpty { return deviceToken }
        if !bootstrapToken.isEmpty { return bootstrapToken }
        return gatewayToken
    }

    private var activeNodeAuthField: String {
        if !deviceToken.isEmpty { return "deviceToken" }
        if !bootstrapToken.isEmpty { return "bootstrapToken" }
        return "token"
    }

    func startNode() {
        guard nodeStatus == .idle || nodeStatus == .error else { return }
        retryWork?.cancel(); retryWork = nil
        connectTimeoutWork?.cancel(); connectTimeoutWork = nil
        nodeWS?.close(); nodeWS = nil
        closeOperator()
        shouldReconnect = true
        isAutoConnect = true
        reconnectAttempts = 0
        pendingRetries = 0
        dialNode(preferRemote: false)
    }

    func stopNode(disableAutoConnect: Bool = true) {
        chat.close()
        shouldReconnect = false
        if disableAutoConnect { isAutoConnect = false }
        connectionGeneration = UUID()
        retryWork?.cancel(); retryWork = nil
        connectTimeoutWork?.cancel(); connectTimeoutWork = nil
        nodeWS?.close(); nodeWS = nil
        closeOperator()
        nodeStatus = .idle
    }

    func resetSetup() {
        stopNode()
        stopVoice()
        gatewayURL = ""
        remoteURL = ""
        gatewayToken = ""
        bootstrapToken = ""
        deviceToken = ""
        cfClientId = ""
        cfClientSecret = ""
        customVoiceEndpoint = ""
        customRemoteVoiceEndpoint = ""
        customVoiceToken = ""
        defaultAgentId = ""
        agents = []
        agentsDefaultId = ""
        activeNodeURL = nil
        PlatformSecrets.delete("ocOperatorGrant")
        PlatformSecrets.delete("ocNodePrivateKey")
        PlatformSecrets.delete("ocTalkDeviceToken")
        nodeLastEvent = "Reset — reconfigure and re-approve on the gateway"
    }

    private func dialNode(preferRemote: Bool) {
        let lan = OpenClawNetworkPolicy.gatewayURL(gatewayURL)
        let remote = OpenClawNetworkPolicy.gatewayURL(remoteURL, remote: true)
        let target: URL?
        if preferRemote, let remote {
            connectedViaRemote = true
            target = remote
        } else if let lan {
            connectedViaRemote = false
            target = lan
        } else if let remote {
            connectedViaRemote = true
            target = remote
        } else {
            target = nil
        }

        guard let url = target else {
            shouldReconnect = false
            nodeStatus = .error
            nodeLastEvent = gatewayURL.isEmpty ? "No gateway URL set" : "Bad gateway URL"
            return
        }

        connectionGeneration = UUID()
        let generation = connectionGeneration
        nodeStatus = .connecting
        gotChallenge = false
        bootstrapping = false
        activeNodeURL = url
        nodeLastEvent = "Dialing \(url.host ?? "gateway")…"

        connectTimeoutWork?.cancel()
        let timeout = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                guard let self, self.connectionGeneration == generation, self.nodeStatus == .connecting else { return }
                self.handleNodeDisconnect("Gateway connection timed out", tryRemoteFailover: !self.connectedViaRemote && remote != nil)
            }
        }
        connectTimeoutWork = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 15, execute: timeout)

        let client = PlatformWebSocket()
        nodeWS = client
        client.onOpen = { [weak self] in
            Task { @MainActor in
                guard let self, self.connectionGeneration == generation, self.nodeStatus == .connecting else { return }
                self.nodeLastEvent = "Socket open — awaiting challenge"
            }
        }
        client.onText = { [weak self] text in
            Task { @MainActor in
                guard let self, self.connectionGeneration == generation else { return }
                self.handleNodeFrame(text)
            }
        }
        client.onClose = { [weak self] reason in
            Task { @MainActor in
                guard let self, self.connectionGeneration == generation else { return }
                switch self.nodeStatus {
                case .idle, .error:
                    return
                case .pending:
                    self.schedulePendingRetry()
                default:
                    let canFailover = !self.connectedViaRemote && OpenClawNetworkPolicy.validWebSocketURL(self.remoteURL) != nil && !self.gotChallenge
                    self.handleNodeDisconnect(reason ?? "connection closed", tryRemoteFailover: canFailover)
                }
            }
        }
        client.connect(url: url, headers: url.scheme == "wss" ? cfHeaders : [])
    }

    private func handleNodeDisconnect(_ reason: String, tryRemoteFailover: Bool) {
        guard shouldReconnect else { return }
        connectTimeoutWork?.cancel(); connectTimeoutWork = nil
        nodeWS?.close(); nodeWS = nil
        closeOperator()
        chat.fail("Gateway disconnected. Reconnect to check history.")
        if tryRemoteFailover {
            nodeLastEvent = "LAN unreachable — switching to remote tunnel…"
            dialNode(preferRemote: true)
            return
        }
        nodeStatus = .error
        let delay = min(30.0, pow(2.0, Double(min(reconnectAttempts, 5))))
        reconnectAttempts += 1
        nodeLastEvent = "\(reason) — reconnecting in \(Int(delay))s"
        scheduleRetry(after: delay)
    }

    private func schedulePendingRetry() {
        guard nodeStatus == .pending, retryWork == nil, shouldReconnect else { return }
        guard pendingRetries < 40 else {
            nodeStatus = .error
            shouldReconnect = false
            nodeLastEvent += " Tap Connect after approval."
            return
        }
        pendingRetries += 1
        scheduleRetry(after: 5)
    }

    private func scheduleRetry(after delay: TimeInterval) {
        guard shouldReconnect, retryWork == nil else { return }
        let generation = connectionGeneration
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                guard let self, self.shouldReconnect, self.connectionGeneration == generation else { return }
                self.retryWork = nil
                self.dialNode(preferRemote: false)
            }
        }
        retryWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func handleNodeFrame(_ text: String) {
        guard let obj = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { return }
        let type = obj["type"] as? String
        if type == "event", let event = obj["event"] as? String {
            if event == "connect.challenge",
               let payload = obj["payload"] as? [String: Any],
               let nonce = payload["nonce"] as? String {
                gotChallenge = true
                sendNodeConnect(nonce: nonce)
            } else if event == "node.invoke.request", nodeStatus == .connected,
                      let payload = obj["payload"] as? [String: Any] {
                handleInvoke(payload)
            }
        } else if type == "res", (obj["id"] as? String) == "connect" {
            guard nodeStatus == .connecting else { return }
            connectTimeoutWork?.cancel(); connectTimeoutWork = nil
            if (obj["ok"] as? Bool) == true {
                nodeStatus = .connected
                reconnectAttempts = 0
                pendingRetries = 0
                retryWork?.cancel(); retryWork = nil
                nodeLastEvent = connectedViaRemote ? "Connected via tunnel" : "Connected as node"
                let payload = obj["payload"] as? [String: Any]
                let auth = payload?["auth"] as? [String: Any]
                let issued = (auth?["deviceToken"] as? String)
                    ?? (auth?["token"] as? String)
                    ?? (payload?["deviceToken"] as? String)
                if let issued, !issued.isEmpty {
                    deviceToken = issued
                    if deviceToken == issued { bootstrapToken = "" }
                }
                if let grant = OpenClawOperatorGrant.handoff(auth: auth, gateway: voiceGatewayIdentity,
                                                            bootstrap: bootstrapping, url: activeNodeURL),
                   let data = try? JSONEncoder().encode(grant) {
                    PlatformSecrets.save("ocOperatorGrant", value: String(decoding: data, as: UTF8.self))
                }
                fetchAgents()
            } else {
                let result = OpenClawPairing.rejection(obj["error"] as? [String: Any] ?? [:])
                nodeLastEvent = result.message
                if result.expired { bootstrapToken = "" }
                if result.pending {
                    nodeStatus = .pending
                    schedulePendingRetry()
                } else {
                    shouldReconnect = false
                    nodeStatus = .error
                }
            }
        }
    }

    private func sendNodeConnect(nonce: String) {
        bootstrapping = activeNodeAuthField == "bootstrapToken"
        let identity = loadOrCreateIdentity()
        let signedAtMs = Int64(Date().timeIntervalSince1970 * 1000)
        let payload = OpenClawSigning.v3Payload(
            deviceId: identity.deviceId, clientId: clientId, mode: "node", role: "node",
            scopes: [], signedAtMs: signedAtMs, credential: activeNodeCredential,
            nonce: nonce, platform: platformName, deviceFamily: deviceFamilyName
        )
        guard let sig = try? identity.privateKey.signature(for: Data(payload.utf8)) else {
            nodeStatus = .error; return
        }
        let params: [String: Any] = [
            "minProtocol": protocolVersion,
            "maxProtocol": protocolVersion,
            "client": [
                "id": clientId, "displayName": deviceName, "version": "1.0.0",
                "platform": platformName, "deviceFamily": deviceFamilyName,
                "mode": "node", "instanceId": identity.deviceId,
            ],
            "role": "node",
            "commands": nodeCommands,
            "device": [
                "id": identity.deviceId,
                "publicKey": OpenClawSigning.base64url(identity.privateKey.publicKey.rawRepresentation),
                "signature": OpenClawSigning.base64url(sig),
                "signedAt": signedAtMs,
                "nonce": nonce,
            ],
            "auth": [activeNodeAuthField: activeNodeCredential],
        ]
        sendNodeFrame(["type": "req", "id": "connect", "method": "connect", "params": params])
    }

    private func sendNodeFrame(_ frame: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: frame),
              let text = String(data: data, encoding: .utf8) else { return }
        nodeWS?.sendText(text)
    }

    private func handleInvoke(_ payload: [String: Any]) {
        guard let id = payload["id"] as? String,
              let nodeId = payload["nodeId"] as? String,
              let command = payload["command"] as? String else { return }
        nodeLastEvent = "Agent asked: \(command)"
        var params: [String: Any] = [:]
        var invalidParams = false
        if let raw = payload["paramsJSON"], !(raw is NSNull) {
            if let text = raw as? String,
               let parsed = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] {
                params = parsed
            } else {
                invalidParams = true
            }
        }
        let result: [String: Any]
        if invalidParams {
            result = ["error": "paramsJSON must contain a JSON object", "code": "INVALID_PARAMS"]
        } else {
            result = executeNodeCommand(command, params: params)
        }
        let envelope = OpenClawInvocation.resultEnvelope(id: id, nodeId: nodeId, result: result)
        sendNodeFrame(["type": "req", "id": UUID().uuidString, "method": "node.invoke.result", "params": envelope])
    }

    private func executeNodeCommand(_ command: String, params: [String: Any]) -> [String: Any] {
        guard allowRateLimitedRequest() else {
            return ["error": "Rate limit reached, try again shortly", "code": "RATE_LIMITED"]
        }
        recordAudit("node: \(command)")
        guard nodeCommands.contains(command) else {
            return ["error": "unsupported command \(command)", "code": "UNSUPPORTED_COMMAND"]
        }
        let required = AgentTrustPolicy.requiredConsents(for: command)
        if let denial = AgentTrustPolicy.consentDenial(requiring: required, isConsented: isConsented) {
            return ["error": denial, "code": "PERMISSION_DENIED"]
        }
        switch command {
        case "battery.get":
            guard let b = PlatformSensors.batterySummary() else { return ["error": "battery unavailable"] }
            return ["battery": b]
        case "location.get":
            guard let loc = PlatformSensors.lastKnownLocation() else { return ["error": "location unavailable"] }
            return ["lat": loc.lat, "lon": loc.lon]
        case "health.snapshot":
            return ["json": PlatformSensors.healthJsonSnapshot()]
        case "heart.get":
            guard let hr = PlatformSensors.latestHeartRateBpm() else { return ["error": "no recent heart rate"] }
            return ["bpm": hr]
        case "steps.get":
            guard let steps = PlatformSensors.todaySteps() else { return ["error": "no step data"] }
            return ["steps": steps]
        case "sleep.get":
            guard let summary = PlatformSensors.sleepSummary() else { return ["error": "no sleep data"] }
            return ["summary": summary]
        case "calendar.get":
            return ["summary": PlatformSensors.calendarSummary() ?? "no events"]
        case "device.info":
            return [
                "platform": platformName,
                "model": PlatformSensors.deviceModel(),
                "app": "AgentOnDemand",
                "session": sessionId,
            ]
        case "system.notify":
            let text = params["text"] as? String ?? "Notification from your agent"
            let critical = params["critical"] as? Bool ?? false
            guard PlatformSensors.postNotification(title: "AgentOnDemand", body: text, critical: critical) else {
                return ["error": "Android notifications are disabled or unavailable", "code": "NOTIFICATION_UNAVAILABLE"]
            }
            return ["ok": true]
        default:
            return ["error": "unsupported command \(command)", "code": "UNSUPPORTED_COMMAND"]
        }
    }

    // MARK: - Operator Agent Roster

    private func fetchAgents() {
        guard operatorAuth(for: "operator.read") != nil, let target = activeNodeURL else {
            nodeLastEvent = "Node connected. Pair with operator access or add a gateway token for agent discovery."
            return
        }
        closeOperator()
        let client = PlatformWebSocket()
        operatorWS = client
        client.onText = { [weak self, weak client] text in
            Task { @MainActor in
                guard let self, let client, self.operatorWS === client else { return }
                self.handleOperatorFrame(text)
            }
        }
        client.connect(url: target, headers: target.scheme == "wss" ? cfHeaders : [])
    }

    private func handleOperatorFrame(_ text: String) {
        guard let obj = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { return }
        let type = obj["type"] as? String
        if type == "event", (obj["event"] as? String) == "connect.challenge",
           let nonce = (obj["payload"] as? [String: Any])?["nonce"] as? String {
            sendOperatorConnect(nonce: nonce)
        } else if type == "res", (obj["id"] as? String) == "connect" {
            if (obj["ok"] as? Bool) == true {
                sendOperatorFrame(["type": "req", "id": "agents.list", "method": "agents.list", "params": [:]])
            } else {
                nodeLastEvent = OpenClawPairing.rejection(obj["error"] as? [String: Any] ?? [:]).message
                closeOperator()
            }
        } else if type == "res", (obj["id"] as? String) == "agents.list" {
            let env = (obj["payload"] as? [String: Any]) ?? obj
            agentsDefaultId = (env["defaultId"] as? String) ?? (env["mainKey"] as? String) ?? ""
            let list = env["agents"] as? [[String: Any]] ?? []
            agents = list.compactMap { entry in
                guard let id = entry["id"] as? String else { return nil }
                let identity = entry["identity"] as? [String: Any]
                let base = (entry["name"] as? String) ?? (entry["identityName"] as? String) ?? (identity?["name"] as? String) ?? id
                let emoji = (entry["identityEmoji"] as? String) ?? (identity?["emoji"] as? String) ?? ""
                return OpenClawAgent(id: id, name: emoji.isEmpty ? base : "\(emoji) \(base)")
            }
            if defaultAgentId.isEmpty, !agentsDefaultId.isEmpty, agents.contains(where: { $0.id == agentsDefaultId }) {
                defaultAgentId = agentsDefaultId
            }
            if !agents.isEmpty {
                nodeLastEvent = "Loaded \(agents.count) agent\(agents.count == 1 ? "" : "s")"
            }
            closeOperator()
        }
    }

    private func operatorAuth(for scope: String) -> (value: String, field: String)? {
        let data = Data(PlatformSecrets.load("ocOperatorGrant").utf8)
        if let grant = OpenClawOperatorGrant.load(data, gateway: voiceGatewayIdentity), grant.allows(scope) {
            return (grant.token, "deviceToken")
        }
        return gatewayToken.isEmpty ? nil : (gatewayToken, "token")
    }

    func openChat(agentID: String) {
        guard nodeStatus == .connected, let target = activeNodeURL else {
            chat.fail("Connect to your gateway to open chat.")
            return
        }
        let writable = operatorAuth(for: "operator.write") != nil
        guard let auth = operatorAuth(for: writable ? "operator.write" : "operator.read") else {
            chat.fail("Pair with a fresh setup code or add a gateway token for chat access.")
            return
        }
        let scopes = writable ? ["operator.read", "operator.write"] : ["operator.read"]
        chat.start(agentID: agentID, client: PlatformWebSocket(), writable: writable, parameters: { [weak self] nonce in
            self?.operatorParameters(nonce: nonce, auth: auth, scopes: scopes)
        }) { client in
            client.connect(url: target, headers: target.scheme == "wss" ? cfHeaders : [])
        }
    }

    private func sendOperatorConnect(nonce: String) {
        guard let auth = operatorAuth(for: "operator.read"),
              let params = operatorParameters(nonce: nonce, auth: auth, scopes: ["operator.read"]) else {
            closeOperator()
            return
        }
        sendOperatorFrame(["type": "req", "id": "connect", "method": "connect", "params": params])
    }

    private func operatorParameters(nonce: String, auth: (value: String, field: String),
                                    scopes: [String]) -> [String: Any]? {
        let identity = loadOrCreateIdentity()
        let signedAtMs = Int64(Date().timeIntervalSince1970 * 1000)
        let payload = OpenClawSigning.v3Payload(
            deviceId: identity.deviceId, clientId: operatorClientId, mode: "ui", role: "operator",
            scopes: scopes, signedAtMs: signedAtMs, credential: auth.value,
            nonce: nonce, platform: platformName, deviceFamily: deviceFamilyName
        )
        guard let sig = try? identity.privateKey.signature(for: Data(payload.utf8)) else { return nil }
        return [
            "minProtocol": protocolVersion, "maxProtocol": protocolVersion,
            "client": [
                "id": operatorClientId, "displayName": deviceName, "version": "1.0.0",
                "platform": platformName, "deviceFamily": deviceFamilyName,
                "mode": "ui", "instanceId": identity.deviceId,
            ],
            "role": "operator", "scopes": scopes,
            "device": [
                "id": identity.deviceId,
                "publicKey": OpenClawSigning.base64url(identity.privateKey.publicKey.rawRepresentation),
                "signature": OpenClawSigning.base64url(sig),
                "signedAt": signedAtMs, "nonce": nonce,
            ],
            "auth": [auth.field: auth.value],
        ]
    }

    private func sendOperatorFrame(_ frame: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: frame),
              let text = String(data: data, encoding: .utf8) else { return }
        operatorWS?.sendText(text)
    }

    private func closeOperator() {
        operatorWS?.close()
        operatorWS = nil
    }

    // MARK: - Live Voice (OpenClaw Talk + Custom Server)

    private var voiceGatewayIdentity: String { gatewayURL + "|" + remoteURL }

    private func voiceCredential() -> (value: String, field: String)? {
        let raw = PlatformSecrets.load("ocTalkDeviceToken")
        if let data = raw.data(using: .utf8),
           let saved = try? JSONSerialization.jsonObject(with: data) as? [String: String],
           saved["gateway"] == voiceGatewayIdentity,
           let val = saved["token"], !val.isEmpty {
            return (val, "deviceToken")
        }
        return operatorAuth(for: "operator.talk")
    }

    private func saveVoiceToken(_ token: String, gatewayIdentity: String) {
        guard voiceGatewayIdentity == gatewayIdentity,
              let data = try? JSONSerialization.data(withJSONObject: ["gateway": gatewayIdentity, "token": token]),
              let str = String(data: data, encoding: .utf8) else { return }
        PlatformSecrets.save("ocTalkDeviceToken", value: str)
    }

    func resetVoiceAccess() {
        stopVoice()
        PlatformSecrets.delete("ocTalkDeviceToken")
        voiceNotice = "Cleared cached Talk token — next call will re-authorize."
    }

    func toggleVoice() {
        if voiceState == .live || voiceState == .connecting {
            stopVoice()
        } else {
            startVoice()
        }
    }

    func startVoice() {
        guard voiceState == .idle || voiceState == .error else { return }
        stopVoice()
        voiceLastError = nil
        voiceNotice = nil
        userTranscript = ""
        assistantTranscript = ""
        activeVoiceModel = ""
        voiceState = .connecting

        if voiceBackend == .openClaw {
            startOpenClawTalk()
        } else {
            startCustomVoice()
        }
    }

    func stopVoice() {
        voiceTimeoutWork?.cancel(); voiceTimeoutWork = nil
        PlatformAudio.stop()
        voiceRelay?.close(); voiceRelay = nil
        customVoiceWS?.close(); customVoiceWS = nil
        scheduledAudio = 0
        playedAudio = 0
        playbackMarks.removeAll()
        isAgentSpeaking = false
        voiceState = .idle
    }

    private func failVoice(_ message: String) {
        voiceLastError = message
        voiceTimeoutWork?.cancel(); voiceTimeoutWork = nil
        PlatformAudio.stop()
        voiceRelay?.close(); voiceRelay = nil
        customVoiceWS?.close(); customVoiceWS = nil
        scheduledAudio = 0
        playedAudio = 0
        playbackMarks.removeAll()
        isAgentSpeaking = false
        voiceState = .error
    }

    private func startOpenClawTalk() {
        let target = activeNodeURL
            ?? OpenClawNetworkPolicy.gatewayURL(gatewayURL)
            ?? OpenClawNetworkPolicy.gatewayURL(remoteURL, remote: true)
        guard let url = target else {
            failVoice("Set an OpenClaw Gateway URL in Settings first.")
            return
        }
        let cred = voiceCredential()
        let gwId = voiceGatewayIdentity
        let transport = PlatformWebSocket()
        let selectedModel = talkModel
        let relay = OpenClawTalkRelay(agentId: defaultAgentId, model: selectedModel.modelID,
                                      provider: selectedModel.provider, client: transport) { [weak self] nonce in
            guard let self, let cred else { return nil }
            return self.operatorParameters(nonce: nonce, auth: cred, scopes: selectedModel.scopes)
        }
        voiceRelay = relay
        relay.onAuthenticated = { [weak self] token in
            Task { @MainActor in self?.saveVoiceToken(token, gatewayIdentity: gwId) }
        }
        relay.onReady = { [weak self, weak relay] contract in
            Task { @MainActor in
                guard let self, let relay, self.voiceRelay === relay, self.voiceState == .connecting else { return }
                let err = PlatformAudio.start(
                    inputRate: Int(contract.inputRate),
                    outputRate: Int(contract.outputRate),
                    onCaptured: { [weak self] b64, rms in
                        Task { @MainActor in self?.handleCapturedAudio(base64: b64, rms: rms, isTalk: true) }
                    },
                    onPlaybackDone: { [weak self] seq in
                        Task { @MainActor in self?.handlePlaybackDone(sequence: seq) }
                    },
                    onInterrupted: { [weak self, weak relay] message in
                        Task { @MainActor in
                            guard let self, let relay, self.voiceRelay === relay else { return }
                            self.failVoice(message)
                        }
                    }
                )
                if !err.isEmpty {
                    self.failVoice(err)
                    return
                }
                self.activeVoiceModel = contract.model
                self.lastVoiceActivityAt = Date()
                self.voiceState = .live
            }
        }
        relay.onAudio = { [weak self, weak relay] data in
            Task { @MainActor in
                guard let self, let relay, self.voiceRelay === relay, self.voiceState == .live else { return }
                self.scheduledAudio += 1
                self.isAgentSpeaking = true
                self.lastVoiceActivityAt = Date()
                PlatformAudio.playBase64(data.base64EncodedString(), sequence: self.scheduledAudio)
            }
        }
        relay.onClear = { [weak self, weak relay] in
            Task { @MainActor in
                guard let self, let relay, self.voiceRelay === relay else { return }
                PlatformAudio.clearPlayback()
                for mark in self.playbackMarks { relay.acknowledgeMark(mark.name) }
                self.playbackMarks.removeAll()
                self.isAgentSpeaking = false
            }
        }
        relay.onMark = { [weak self, weak relay] name in
            Task { @MainActor in
                guard let self, let relay, self.voiceRelay === relay else { return }
                self.playbackMarks.append((name, self.scheduledAudio))
                self.flushPlayedMarks()
            }
        }
        relay.onTranscript = { [weak self, weak relay] role, text in
            Task { @MainActor in
                guard let self, let relay, self.voiceRelay === relay else { return }
                self.voiceNotice = nil
                if role == "user" { self.userTranscript = text }
                if role == "assistant" { self.assistantTranscript = text }
            }
        }
        relay.onNotice = { [weak self, weak relay] msg in
            Task { @MainActor in
                guard let self, let relay, self.voiceRelay === relay else { return }
                self.voiceNotice = msg
            }
        }
        relay.onError = { [weak self, weak relay] msg in
            Task { @MainActor in
                guard let self, let relay, self.voiceRelay === relay else { return }
                self.failVoice(msg)
            }
        }
        relay.onEnded = { [weak self, weak relay] in
            Task { @MainActor in
                guard let self, let relay, self.voiceRelay === relay else { return }
                if let notice = self.voiceNotice { self.failVoice(notice) }
                else { self.stopVoice() }
            }
        }
        relay.start { client in
            client.connect(url: url, headers: url.scheme == "wss" ? cfHeaders : [])
        }
    }

    private func startCustomVoice() {
        let base: String
        if !customVoiceEndpoint.isEmpty {
            base = customVoiceEndpoint
        } else if connectedViaRemote, !customRemoteVoiceEndpoint.isEmpty {
            base = customRemoteVoiceEndpoint
        } else {
            base = OpenClawVoiceRouting.voiceURL(fromGateway: gatewayURL) ?? ""
        }
        guard var comps = URLComponents(string: base), comps.scheme?.hasPrefix("ws") == true else {
            failVoice("Set a valid custom voice endpoint in Settings.")
            return
        }
        var items = comps.queryItems ?? []
        if !customVoiceToken.isEmpty { items.append(URLQueryItem(name: "token", value: customVoiceToken)) }
        items.append(URLQueryItem(name: "device", value: "android"))
        if !defaultAgentId.isEmpty { items.append(URLQueryItem(name: "agent", value: defaultAgentId)) }
        comps.queryItems = items
        guard let url = comps.url else { failVoice("Invalid custom voice URL."); return }

        let client = PlatformWebSocket()
        customVoiceWS = client
        client.onOpen = { [weak self, weak client] in
            Task { @MainActor in
                guard let self, let client, self.customVoiceWS === client, self.voiceState == .connecting else { return }
                self.voiceTimeoutWork?.cancel(); self.voiceTimeoutWork = nil
                let err = PlatformAudio.start(
                    inputRate: 16000,
                    outputRate: 24000,
                    onCaptured: { [weak self] b64, rms in
                        Task { @MainActor in self?.handleCapturedAudio(base64: b64, rms: rms, isTalk: false) }
                    },
                    onPlaybackDone: { [weak self] seq in
                        Task { @MainActor in self?.handlePlaybackDone(sequence: seq) }
                    },
                    onInterrupted: { [weak self, weak client] message in
                        Task { @MainActor in
                            guard let self, let client, self.customVoiceWS === client else { return }
                            self.failVoice(message)
                        }
                    }
                )
                if !err.isEmpty { self.failVoice(err); return }
                self.lastVoiceActivityAt = Date()
                self.voiceState = .live
            }
        }
        client.onData = { [weak self, weak client] data in
            Task { @MainActor in
                guard let self, let client, self.customVoiceWS === client, self.voiceState == .live else { return }
                self.scheduledAudio += 1
                self.isAgentSpeaking = true
                self.lastVoiceActivityAt = Date()
                PlatformAudio.playBase64(data.base64EncodedString(), sequence: self.scheduledAudio)
            }
        }
        client.onClose = { [weak self, weak client] reason in
            Task { @MainActor in
                guard let self, let client, self.customVoiceWS === client else { return }
                self.failVoice("Voice socket closed: \(reason ?? "disconnected")")
            }
        }
        let timeout = DispatchWorkItem { [weak self, weak client] in
            Task { @MainActor in
                guard let self, let client, self.customVoiceWS === client, self.voiceState == .connecting else { return }
                self.failVoice("Custom voice connection timed out")
            }
        }
        voiceTimeoutWork = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 15, execute: timeout)
        client.connect(url: url, headers: url.scheme == "wss" ? cfHeaders : [])
    }

    private func handleCapturedAudio(base64: String, rms: Double, isTalk: Bool) {
        guard voiceState == .live else { return }
        if autoStopOnSilence {
            if rms > 0.02 {
                lastVoiceActivityAt = Date()
            } else if !isAgentSpeaking, Date().timeIntervalSince(lastVoiceActivityAt) > silenceTimeout {
                stopVoice()
                return
            }
        }
        guard let data = Data(base64Encoded: base64), !data.isEmpty else { return }
        if isTalk {
            voiceRelay?.appendAudio(data)
        } else {
            customVoiceWS?.sendData(data)
        }
    }

    private func handlePlaybackDone(sequence: Int) {
        playedAudio = max(playedAudio, sequence)
        if playedAudio >= scheduledAudio {
            isAgentSpeaking = false
        }
        flushPlayedMarks()
    }

    private func flushPlayedMarks() {
        let readyMarks = playbackMarks.filter { $0.after <= playedAudio }
        playbackMarks.removeAll { $0.after <= playedAudio }
        for mark in readyMarks { voiceRelay?.acknowledgeMark(mark.name) }
    }
}
