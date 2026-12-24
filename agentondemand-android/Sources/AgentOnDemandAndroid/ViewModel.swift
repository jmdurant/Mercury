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
    let secretState: String
    let timer: Int
    let canStartSecret: Bool
    let canSendPhotos: Bool?
    let source: Int64?
    let firstName: String?
    let lastName: String?
    let username: String?
    let deleted: Bool
    let blocked: Bool
    let scam: Bool
    let fake: Bool

    var identity: TelegramChatIdentity {
        TelegramChatIdentity(chatID: id, title: title, firstName: firstName, lastName: lastName,
                             username: username, deleted: deleted, scam: scam, fake: fake, blocked: blocked)
    }
    var secret: Bool { !secretState.isEmpty }
    var displayTitle: String { (secret ? "🔒 " : "") + identity.title }
}

struct TelegramMessageRow: Identifiable, Hashable, Codable {
    let id: Int64
    let chatId: Int64
    let text: String
    let date: Int
    let isOutgoing: Bool
    let kind: String
    let fileId: Int?
    let duration: Int?
    let oldId: Int64?
    let deletionSession: Int64?
    var reactions: [TelegramReaction]?
    let replyToID: Int64?
    let canReply: Bool?
    let failed: Bool?
    let automatic: Bool?
    let mediaSpoiler: Bool?
    let blocks: [MessageSegment.Preformatted]?
    let canCopy: Bool?
    let buttonRows: [[TelegramInlineButton]]?

    var playbackKey: String { "\(chatId):\(id)" }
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
        case .local: return "Uses the rc-voice provider on the Gateway: a local Nemotron engine hears and speaks, and your OpenClaw agent answers. Pairing with a setup code grants the Talk access it needs."
        }
    }
}

@MainActor
@Observable
final class AppViewModel {
    static let shared = AppViewModel()
    #if os(Android)
    let isWatch = AndroidPlatform.shared.isWatch()
    #else
    let isWatch = false
    #endif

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
    var filterLocalLive = UserDefaults.standard.object(forKey: "filterLocalLive") as? Bool ?? true {
        didSet { UserDefaults.standard.set(filterLocalLive, forKey: "filterLocalLive") }
    }
    var defaultAgentId: String { didSet { UserDefaults.standard.set(defaultAgentId, forKey: "liveVoiceDefaultAgent") } }
    var customVoiceEndpoint: String { didSet { UserDefaults.standard.set(customVoiceEndpoint, forKey: "liveVoiceEndpoint") } }
    var customRemoteVoiceEndpoint: String { didSet { UserDefaults.standard.set(customRemoteVoiceEndpoint, forKey: "liveVoiceRemote") } }
    var customVoiceToken: String { didSet { PlatformSecrets.save("liveVoiceToken", value: customVoiceToken) } }
    var autoStopOnSilence: Bool { didSet { UserDefaults.standard.set(autoStopOnSilence, forKey: "liveVoiceAutoStop") } }
    var silenceTimeout: Double { didSet { UserDefaults.standard.set(min(30, max(3, silenceTimeout)), forKey: "liveVoiceSilenceTimeout") } }
    var allowCityLookup = UserDefaults.standard.bool(forKey: "allowCityLookup") {
        didSet { UserDefaults.standard.set(allowCityLookup, forKey: "allowCityLookup") }
    }
    var allowForecast = UserDefaults.standard.bool(forKey: "allowForecast") {
        didSet { UserDefaults.standard.set(allowForecast, forKey: "allowForecast") }
    }
    var naturalQuestions = UserDefaults.standard.bool(forKey: "naturalQuestions") {
        didSet { UserDefaults.standard.set(naturalQuestions, forKey: "naturalQuestions") }
    }
    var reminders: [String] = [] {
        didSet { Self.saveStringArray(reminders, forKey: "localReminders") }
    }
    var commandToken: String { didSet { PlatformSecrets.save("agentToken", value: commandToken) } }
    var telegramApiIdOverride: String { didSet { UserDefaults.standard.set(telegramApiIdOverride, forKey: "tgApiId") } }
    var telegramApiHashOverride: String { didSet { PlatformSecrets.save("tgApiHash", value: telegramApiHashOverride) } }

    // MARK: - Telegram (TDLib) Runtime State
    private var telegramConnection = "none"
    var telegramAuthState: TelegramAuthState = .idle
    var telegramError: String?
    var privacyBusy = false
    var privacyError: String?
    var newSecret: TelegramChatRow?
    var timers: [Int64: Int] = [:]
    var controlURL: URL? { ChatPrivacy.dashboard(activeNodeURL) }

    func updatePrivacy(_ chat: TelegramChatRow, timer: Int?) {
        guard !privacyBusy, telegramAuthState == .ready else { return }
        privacyError = nil
        #if os(Android)
        if let timer, ChatPrivacy.timers(secret: chat.secret).contains(timer) {
            privacyBusy = true
            AndroidPlatform.shared.tdlibSetTimer(chat: chat.id, seconds: timer)
        } else if timer == nil && chat.canStartSecret {
            newSecret = nil
            privacyBusy = true
            AndroidPlatform.shared.tdlibCreateSecret(chat: chat.id)
        }
        #endif
    }

    func state(for chat: TelegramChatRow) -> String {
        telegramChats.first(where: { $0.id == chat.id })?.secretState ?? chat.secretState
    }
    var telegramChats: [TelegramChatRow] = []
    var visibleTelegramChats: [TelegramChatRow] { telegramChats.filter { $0.identity.filterReason == nil } }
    var filteredTelegramChats: [TelegramChatRow] { telegramChats.filter { $0.identity.filterReason != nil } }
    private var chatLoadRevision = 0
    var isLoadingChats: Bool = false
    var selectedTab = "chats"
    var pendingShares: [String] = []
    // Skip observes this model, not nested AgentCore objects. Invalidate the
    // chat list and any open detail/settings views on the same interaction.
    private let storedInbox = ConversationInbox(
        load: { UserDefaults.standard.string(forKey: $0) },
        save: { UserDefaults.standard.set($1, forKey: $0) }
    )
    private var inboxRevision = 0
    var inbox: ConversationInbox {
        _ = inboxRevision
        return storedInbox
    }
    func setInboxLink(chat: Int64, agent: String?) {
        guard !callActive, visibleTelegramChats.contains(where: { $0.id == chat && !$0.secret }) else { return }
        if let agent {
            guard !agent.isEmpty, inboxAgents.contains(where: { $0.id == agent }),
                  inbox.linkedChat(agent, gateway: voiceGatewayIdentity) == nil else { return }
        }
        inbox.link(chat: chat, to: agent, gateway: voiceGatewayIdentity)
        inboxRevision += 1
    }
    func toggleAgentPin(_ agent: String) {
        inbox.togglePin(agent, gateway: voiceGatewayIdentity)
        inboxRevision += 1
    }
    var hasGateway: Bool { !gatewayURL.isEmpty || !remoteURL.isEmpty }
    var inboxAgents: [OpenClawAgent] {
        guard nodeStatus == .connected else { return [] }
        return agents.isEmpty ? [OpenClawAgent(id: agentsDefaultId, name: "Gateway agent")] : agents
    }
    func groupedAgent(_ chat: TelegramChatRow) -> OpenClawAgent? {
        guard !chat.secret, chat.identity.filterReason == nil,
              let id = inbox.linkedAgent(chat.id, gateway: voiceGatewayIdentity) else { return nil }
        return inboxAgents.first { $0.id == id }
    }
    var standaloneAgents: [OpenClawAgent] {
        let linked = Set(visibleTelegramChats.compactMap { groupedAgent($0)?.id })
        return inboxAgents.filter { !linked.contains($0.id) }
    }
    func pinned(_ agent: OpenClawAgent) -> Bool {
        inbox.isPinned(agent.id, gateway: voiceGatewayIdentity)
    }
    func pinned(_ row: TelegramChatRow) -> Bool {
        pinnedChatIds.contains(row.id) || groupedAgent(row).map { pinned($0) } == true
    }
    func toggleInboxPin(_ row: TelegramChatRow) {
        if let agent = groupedAgent(row), pinned(agent) {
            toggleAgentPin(agent.id)
            if !pinnedChatIds.contains(row.id) { return }
        }
        togglePinChat(row.id)
    }
    func isAgentRow(_ row: TelegramChatRow) -> Bool {
        !row.secret && (groupedAgent(row) != nil || assistantChatIds.contains(row.id))
    }
    var telegramPath: [TelegramChatRow] = []
    var pendingChat: Int64?
    var activeChatId: Int64?
    var activeChatMessages: [TelegramMessageRow] = []
    var pinnedChatIds: Set<Int64> = []
    var assistantChatIds: Set<Int64> = []
    var autoplayChats: Set<Int64> = []
    @ObservationIgnored weak var activeSearch: TelegramSearch?
    private(set) var deletedMessageIDs = Set<Int64>()
    var recordingChat: Int64?
    var playingNote = ""
    var loadingNote = false
    private(set) var linkedAgents: [String: String] = [:]
    private var historyRevision = 0
    private var historyCursor: Int64 = 0
    var historyLoading = false
    var historyEnded = false
    var historyFailed = false

    // MARK: - Consent & Audit
    var consentRevision: Int = 0
    var auditLog: [String] = []

    // MARK: - Node Runtime State
    var nodeStatus: NodeStatus = .idle {
        didSet {
            if oldValue == .connected && nodeStatus != .connected {
                actionReview.cancelGatewayRequest()
            }
        }
    }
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
    var isThinking = false
    /// Seconds of audible reply played this turn; paces the Talk transcript.
    private var spokenSeconds = 0.0
    private var pendingAudibleSeconds: [Int: Double] = [:]
    /// How far into `assistantTranscript` playback has reached, in characters, while the agent speaks.
    var spokenCharacters: Int? {
        isAgentSpeaking ? Int(spokenSeconds * SpokenTranscript.charactersPerSecond) : nil
    }

    // MARK: - Private Transport & Protocol State
    private let protocolVersion = 4
    // The node connection identifies as the official Android client so a setup
    // code's bootstrap also hands off the operator grant (see the iOS node).
    private let clientId = "openclaw-android"
    private let operatorClientId = "openclaw-android"
    private let platformName = "android"
    private let deviceFamilyName = "android"
    private let nodeCommands = [
        "battery.get", "location.get", "health.snapshot", "device.info", "device.status",
        "heart.get", "steps.get", "sleep.get", "calendar.get", "system.notify", "workout.get", "weather.get",
    ] + DeviceAction.Kind.android.map(\.rawValue)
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
    private var visibleChatAgent: String?
    private var chatSuspended = false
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
        reminders = Self.loadStringArray(forKey: "localReminders")
        autoplayChats = Set(Self.loadInt64Array(forKey: "telegramAutoplay"))
        if let raw = d.string(forKey: "chatAgents"),
           let links = try? JSONDecoder().decode([String: String].self, from: Data(raw.utf8)) {
            linkedAgents = links
        }
        pinnedChatIds = Set(Self.loadInt64Array(forKey: "pinnedChatIds"))
        assistantChatIds = Set(Self.loadInt64Array(forKey: "assistantChatIds"))
        auditLog = Self.loadStringArray(forKey: "agentAuditLog").reversed()
        observeChat()
        observeTurn()
        observeAction()
    }

    let actionReview = DeviceActionReview(
        load: { UserDefaults.standard.string(forKey: $0) },
        save: { UserDefaults.standard.set($1, forKey: $0) }
    )
    private(set) var pendingAction: DeviceActionReview.Request?
    private func observeAction() {
        pendingAction = withObservationTracking {
            actionReview.pending
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeAction() }
        }
    }

    func actionMode(_ kind: DeviceAction.Kind) -> DeviceAction.Mode {
        _ = consentRevision
        return actionReview.mode(for: kind)
    }

    func setActionMode(_ mode: DeviceAction.Mode, for kind: DeviceAction.Kind) {
        actionReview.setMode(mode, for: kind)
        consentRevision += 1
    }

    var allowedPackage: String {
        _ = consentRevision
        return actionReview.androidPackage
    }

    func chooseApp() {
        #if os(Android)
        AndroidPlatform.shared.selectLauncher { name in
            Task { @MainActor in
                self.actionReview.androidPackage = name
                self.consentRevision += 1
            }
        }
        #endif
    }

    private func openAction(_ action: DeviceAction, telegramChat: Int64? = nil,
                            timeoutMs: Int = 25000) async throws -> String {
        let generation = connectionGeneration
        let mode = try await actionReview.request(action, telegramChat: telegramChat, timeoutMs: timeoutMs)
        guard actionReview.canPerform(action, under: mode) else { throw ActionFailure.cancelled }
        if let telegramChat {
            guard assistantChatIds.contains(telegramChat) else { throw ActionFailure.cancelled }
        } else {
            guard generation == connectionGeneration, nodeStatus == .connected else { throw ActionFailure.cancelled }
        }
        let required = AgentTrustPolicy.requiredConsents(for: action.kind.rawValue)
        guard AgentTrustPolicy.consentDenial(requiring: required, isConsented: isConsented) == nil else {
            throw ActionFailure.disabled
        }
        let result: String
        switch action.kind {
        case .reminder:
            guard reminders.count < 200 else { throw ActionFailure("UNAVAILABLE", "Complete some reminders first.") }
            reminders.append(action.value)
            result = "Saved in AgentOnDemand reminders."
        case .launchApp:
            guard PlatformSensors.launchSelected(action.value) else { throw ActionFailure.unavailable }
            result = "Requested the selected app."
        default:
            guard let url = action.launchURL(android: true),
                  PlatformSensors.openExternalURL(url.absoluteString) else { throw ActionFailure.unavailable }
            result = "Sent the link to Android."
        }
        recordAudit((mode == .automatic ? "automatic " : "approved ") + action.kind.rawValue)
        return result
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
        chatsRefreshWork?.cancel()
        chatLoadRevision += 1
        isLoadingChats = false
        telegramChats = []
        closeTelegramChat()
        PlatformTelegram.logOut()
    }

    func refreshTelegramChats() {
        guard telegramAuthState == .ready else { return }
        chatLoadRevision += 1
        let revision = chatLoadRevision
        isLoadingChats = true
        PlatformTelegram.loadChats(limit: 50) { [weak self] json in
            Task { @MainActor in
                guard let self, self.chatLoadRevision == revision, self.telegramAuthState == .ready else { return }
                self.isLoadingChats = false
                guard let data = json.data(using: .utf8),
                      let rows = try? JSONDecoder().decode([TelegramChatRow].self, from: data) else { return }
                self.telegramChats = rows.sorted { $0.date > $1.date }
                self.routeToChat()
            }
        }
    }

    func routeToChat() {
        guard let pendingChat, let chat = telegramChats.first(where: { $0.id == pendingChat }) else { return }
        self.pendingChat = nil
        telegramPath = [chat]
    }

    func voiceAgent(for chat: TelegramChatRow) -> String? {
        guard !chat.secret, chat.identity.filterReason == nil else { return nil }
        if let grouped = groupedAgent(chat) { return grouped.id }
        if let explicit = linkedAgents[String(chat.id)] { return explicit }
        guard chat.identity.canMatchByTitle else { return nil }
        let title = OpenClawVoiceRouting.normalizeName(chat.title)
        guard !title.isEmpty else { return nil }
        let matches = agents.filter { OpenClawVoiceRouting.normalizeName($0.name) == title }
        if matches.count == 1 { return matches[0].id }
        guard assistantChatIds.contains(chat.id) else { return nil }
        let id = OpenClawVoiceRouting.defaultAgentId(fromTitle: chat.title)
        return id.isEmpty ? nil : id
    }

    func linkAgent(_ agentId: String, to chat: Int64) {
        guard !callActive, let row = visibleTelegramChats.first(where: { $0.id == chat && !$0.secret }),
              groupedAgent(row) == nil else { return }
        let id = agentId.trimmingCharacters(in: .whitespacesAndNewlines)
        linkedAgents[String(chat)] = id.isEmpty ? nil : id
        if let data = try? JSONEncoder().encode(linkedAgents) {
            UserDefaults.standard.set(String(decoding: data, as: UTF8.self), forKey: "chatAgents")
        }
    }

    func setAutoplay(_ enabled: Bool, chat: Int64) {
        if enabled {
            guard visibleTelegramChats.contains(where: { $0.id == chat && !$0.secret }) else { return }
            autoplayChats.insert(chat)
        }
        else { autoplayChats.remove(chat); PlatformTelegram.stopPlaying() }
        Self.saveInt64Array(Array(autoplayChats), forKey: "telegramAutoplay")
    }

    func playNote(_ row: TelegramMessageRow, automatic: Bool = false) {
        guard !callActive, recordingChat == nil, let file = row.fileId, row.kind == "voice" else { return }
        if !automatic && playingNote == row.playbackKey { PlatformTelegram.stopPlaying() }
        else { PlatformTelegram.play(row, fileID: file, automatic: automatic) }
    }

    func recordNote(chat: Int64) {
        guard activeChatId == chat, !callActive, recordingChat == nil else { return }
        let error = PlatformTelegram.record(chat)
        if error.isEmpty { recordingChat = chat; telegramError = nil }
        else { telegramError = error }
    }

    func finishNote(send: Bool, once: Bool = false) {
        guard let chat = recordingChat else { return }
        recordingChat = nil
        PlatformTelegram.finishRecording(send: send && activeChatId == chat && actionReview.foreground, once: once)
    }

    func openTelegramChat(_ chatId: Int64) {
        historyRevision += 1
        activeChatId = chatId
        deletedMessageIDs.removeAll()
        activeChatMessages = []
        historyCursor = 0
        historyLoading = false
        historyEnded = false
        historyFailed = false
        PlatformTelegram.openChat(chatId)
        Task { await loadOlderMessages(chatId) }
    }

    func loadOlderMessages(_ chatId: Int64) async {
        guard activeChatId == chatId, !historyLoading, !historyEnded else { return }
        historyLoading = true
        let revision = historyRevision
        let initial = historyCursor == 0
        let page = await TelegramHistory.read(chat: chatId, before: historyCursor, limit: 40,
                                              id: \TelegramMessageRow.id, chatID: \.chatId) { cursor, limit in
            guard self.historyRevision == revision, self.activeChatId == chatId else { throw CancellationError() }
            let json: String = await withCheckedContinuation { continuation in
                PlatformTelegram.loadHistory(chatId: chatId, before: cursor, limit: limit) {
                    continuation.resume(returning: $0)
                }
            }
            return try JSONDecoder().decode([TelegramMessageRow].self, from: Data(json.utf8))
        }
        guard activeChatId == chatId, historyRevision == revision else { return }
        historyLoading = false
        historyFailed = page.failed
        historyEnded = page.exhausted
        historyCursor = page.cursor
        activeChatMessages = TelegramDelivery.merge(history: page.rows, live: activeChatMessages,
                                                    retired: deletedMessageIDs)
        if initial, let last = activeChatMessages.last {
            PlatformTelegram.markRead(chatId: chatId, messageId: last.id)
        }
    }

    func closeTelegramChat() {
        finishNote(send: false)
        PlatformTelegram.stopPlaying()
        historyRevision += 1
        activeSearch?.clear()
        activeSearch = nil
        historyLoading = false
        if let chatId = activeChatId {
            PlatformTelegram.closeChat(chatId)
        }
        activeChatId = nil
        activeChatMessages = []
    }

    func tapTelegramButton(_ button: TelegramInlineButton, on row: TelegramMessageRow) {
        guard activeChatId == row.chatId, activeChatMessages.contains(row),
              row.buttonRows?.contains(where: { $0.contains(button) }) == true else { return }
        #if os(Android)
        AndroidPlatform.shared.tdlibTapButton(chat: row.chatId, message: row.id, row: button.row,
                                            column: button.column, key: button.key)
        #endif
    }

    func copyTelegramText(_ row: TelegramMessageRow, codeID: Int? = nil) {
        guard activeChatId == row.chatId, row.canCopy == true, activeChatMessages.contains(row) else { return }
        guard telegramChats.first(where: { $0.id == row.chatId })?.secret != true else { return }
        var text = row.text
        if let codeID {
            let parts = MessageSegment.parse(row.text, blocks: row.blocks ?? [])
            guard case let .code(_, _, code)? = parts.first(where: { $0.id == codeID }) else { return }
            text = code
        }
        #if os(Android)
        AndroidPlatform.shared.copyMessage(text)
        #endif
    }

    func sendTelegramMessage(_ text: String, to chatId: Int64, replyingTo target: Int64? = nil, completed: @escaping (Bool) -> Void = { _ in }) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { completed(false); return }
        if let target, activeChatId != chatId || !activeChatMessages.contains(where: {
            $0.chatId == chatId && $0.id == target && $0.canReply == true
        }) {
            telegramError = "The original message is unavailable. Cancel the reply to send separately."
            completed(false)
            return
        }
        PlatformTelegram.sendText(chatId: chatId, text: trimmed, replyId: target ?? 0, completed: completed)
    }

    func togglePinChat(_ chatId: Int64) {
        if pinnedChatIds.contains(chatId) { pinnedChatIds.remove(chatId) }
        else { pinnedChatIds.insert(chatId) }
        Self.saveInt64Array(Array(pinnedChatIds), forKey: "pinnedChatIds")
    }

    func toggleAssistantChat(_ chatId: Int64) {
        if assistantChatIds.contains(chatId) { assistantChatIds.remove(chatId) }
        else {
            guard visibleTelegramChats.contains(where: { $0.id == chatId && !$0.secret }) else { return }
            assistantChatIds.insert(chatId)
        }
        Self.saveInt64Array(Array(assistantChatIds), forKey: "assistantChatIds")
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
        case "connection":
            telegramConnection = payload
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
            case "logging_out":
                telegramConnection = "none"
                telegramAuthState = .loggingOut
                inbox.clearTelegramLinks()
                telegramChats = []
                newSecret = nil
                timers = [:]
                privacyBusy = false
                privacyError = nil
                closeTelegramChat()
                telegramPath = []
                pendingChat = nil
                pendingShares.removeAll()
                autoplayChats.removeAll()
                linkedAgents.removeAll()
                assistantChatIds.removeAll()
                pinnedChatIds.removeAll()
                for key in ["telegramAutoplay", "chatAgents", "assistantChatIds", "pinnedChatIds"] {
                    UserDefaults.standard.removeObject(forKey: key)
                }
            default: telegramAuthState = .idle
            }
        case "timer", "timer_saved":
            if kind == "timer_saved" { privacyBusy = false }
            let parts = payload.split(separator: ":")
            if parts.count == 2, let chat = Int64(parts[0]), let seconds = Int(parts[1]) {
                timers[chat] = seconds
            }
        case "secret_created":
            privacyBusy = false
            guard telegramAuthState == .ready,
                  let row = try? JSONDecoder().decode(TelegramChatRow.self, from: Data(payload.utf8)),
                  row.secret else { return }
            newSecret = row
            if !telegramChats.contains(where: { $0.id == row.id }) { telegramChats.insert(row, at: 0) }
            scheduleChatsRefresh()
        case "privacy_error":
            privacyBusy = false
            privacyError = payload
        case "end_voice": stopVoice()
        case "record_error":
            recordingChat = nil
            telegramError = payload
        case "loading_note":
            playingNote = payload
            loadingNote = true
        case "playing":
            playingNote = payload
            loadingNote = false
        case "error":
            telegramError = payload
        case "chats_dirty":
            if telegramAuthState == .ready { scheduleChatsRefresh() }
        case "new_message":
            guard let data = payload.data(using: .utf8),
                  let msg = try? JSONDecoder().decode(TelegramMessageRow.self, from: data) else { return }
            if activeChatId == msg.chatId {
                guard !deletedMessageIDs.contains(msg.id) else { return }
                if let idx = activeChatMessages.firstIndex(where: { $0.id == msg.id }) {
                    activeChatMessages[idx] = msg
                } else {
                    activeChatMessages.append(msg)
                }
                PlatformTelegram.markRead(chatId: msg.chatId, messageId: msg.id)
            }
            guard msg.automatic == true else { return }
            if !msg.isOutgoing, msg.kind == "voice", autoplayChats.contains(msg.chatId),
               actionReview.foreground, abs(Date().timeIntervalSince1970 - Double(msg.date)) < 60 {
                playNote(msg, automatic: true)
            }
            if !msg.isOutgoing, msg.kind == "text", assistantChatIds.contains(msg.chatId) {
                Task { await self.handleAssistantTelegramCommand(msg) }
            }
        case "reactions":
            struct Change: Decodable {
                let chat: Int64
                let message: Int64
                let values: [TelegramReaction]
            }
            guard let change = try? JSONDecoder().decode(Change.self, from: Data(payload.utf8)),
                  activeChatId == change.chat,
                  let index = activeChatMessages.firstIndex(where: { $0.chatId == change.chat && $0.id == change.message })
            else { return }
            activeChatMessages[index].reactions = change.values
        case "sent", "message_content":
            guard let msg = try? JSONDecoder().decode(TelegramMessageRow.self, from: Data(payload.utf8)),
                  activeChatId == msg.chatId else { return }
            if kind == "message_content" { activeSearch?.invalidate(msg.id) }
            if let oldID = msg.oldId {
                TelegramDelivery.apply(msg, replacing: oldID, rows: &activeChatMessages, retired: &deletedMessageIDs)
            } else if let index = activeChatMessages.firstIndex(where: { $0.id == msg.id }) {
                activeChatMessages[index] = msg
            }
        case "delete_messages":
            guard let data = payload.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let chatId = (obj["chatId"] as? NSNumber)?.int64Value,
                  let ids = (obj["messageIds"] as? [NSNumber])?.map({ $0.int64Value }),
                  activeChatId == chatId else { return }
            let deleted = Set(ids)
            deletedMessageIDs.formUnion(deleted)
            activeChatMessages.removeAll { deleted.contains($0.id) }
        default:
            break
        }
    }

    private func handleAssistantTelegramCommand(_ message: TelegramMessageRow) async {
        guard assistantChatIds.contains(message.chatId) else { return }
        var rawText = message.text
        if !commandToken.isEmpty {
            let prefix = "#\(commandToken) "
            guard rawText.hasPrefix(prefix) else { return }
            rawText = "#" + rawText.dropFirst(prefix.count)
        }
        var text = rawText.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.hasPrefix("#") {
            guard naturalQuestions, commandToken.isEmpty, let command = AgentReadQuery.command(for: text) else { return }
            text = command
        }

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
            response = await PlatformSensors.healthJsonSnapshot()
        } else if text == "#session" || text == "#whoami" {
            response = "session: \(sessionId)"
        } else if text == "#capabilities" || text == "#caps" {
            response = """
            {"platform":"android","health_connect":\(PlatformSensors.isHealthConnectAvailable()),"commands":["#json","#status","#capabilities","#session","#heart","#steps","#sleep","#health","#workout","#weather","#calendar","#reminders","#location","#altitude","#focus","#battery","#open","#navigate","#remind","#alert","#notify","#help"]}
            """
        } else if text == "#workout" {
            response = await PlatformSensors.workoutSummary() ?? "No recent workout available."
        } else if text == "#weather" {
            Task { @MainActor in
                let result = await self.weatherResult()
                guard self.assistantChatIds.contains(message.chatId), self.isConsented(.location) else { return }
                let text = result["summary"] as? String ?? result["error"] as? String ?? "Forecast unavailable."
                PlatformTelegram.sendText(chatId: message.chatId, text: text)
            }
            return
        } else if text == "#reminder" || text == "#reminders" {
            response = reminders.first.map { "Next reminder: " + $0 } ?? "No pending reminders."
        } else if text == "#status" || text == "#full" || text == "#dump" || text == "#health" {
            var parts: [String] = []
            if let hr = await PlatformSensors.latestHeartRateBpm() { parts.append("Heart rate: \(hr) bpm") }
            if let steps = await PlatformSensors.todaySteps() { parts.append("Steps today: \(steps)") }
            if let sleep = await PlatformSensors.sleepSummary() { parts.append(sleep) }
            if text != "#health" {
                parts.append(PlatformSensors.focusSummary())
                if case .available(let cal) = await PlatformSensors.calendarAvailability() { parts.append(cal) }
                if let reminder = reminders.first { parts.append("Next reminder: " + reminder) }
                let altitude = PlatformSensors.altitudeSummary()
                if altitude.hasPrefix("Altitude:") { parts.append(altitude) }
                guard assistantChatIds.contains(message.chatId), required.allSatisfy(isConsented) else { return }
                if let location = await PlatformSensors.locationSummary(lookupCity: allowCityLookup) { parts.append(location) }
                if let bat = PlatformSensors.batterySummary() { parts.append(bat) }
            }
            response = parts.isEmpty ? "No sensor data available" : parts.joined(separator: "\n")
        } else if text == "#heart" || text == "#hr" || text == "#heartrate" {
            response = (await PlatformSensors.latestHeartRateBpm()).map { "Heart rate: \($0) bpm" } ?? "No recent heart rate available."
        } else if text == "#steps" {
            response = (await PlatformSensors.todaySteps()).map { "Steps today: \($0)" } ?? "No step data available."
        } else if text == "#sleep" {
            response = await PlatformSensors.sleepSummary() ?? "No recent sleep data available."
        } else if text == "#calendar" || text == "#cal" {
            response = await PlatformSensors.calendarAvailability().message
        } else if text == "#location" || text == "#loc" {
            response = await PlatformSensors.locationSummary(lookupCity: allowCityLookup) ?? "No location fix available in the last five minutes."
        } else if text == "#focus" || text == "#dnd" {
            response = PlatformSensors.focusSummary()
        } else if text == "#altitude" || text == "#alt" {
            response = PlatformSensors.altitudeSummary()
        } else if text == "#battery" || text == "#bat" {
            response = PlatformSensors.batterySummary()
        } else if let kind = DeviceAction.Kind.telegramCommand(text), DeviceAction.Kind.android.contains(kind) {
            let value = String(rawText.trimmingCharacters(in: .whitespacesAndNewlines).drop(while: { !$0.isWhitespace }))
            Task { @MainActor in
                let result: String
                do {
                    result = try await self.openAction(DeviceAction(kind: kind, value: value), telegramChat: message.chatId)
                } catch let failure as ActionFailure {
                    self.recordAudit(failure.code + " " + kind.rawValue)
                    result = failure.message
                } catch { result = "Could not open the requested app." }
                PlatformTelegram.sendText(chatId: message.chatId, text: result)
            }
            return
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
            #health #heart #steps #sleep #workout #calendar #location #weather #battery
            #focus (#dnd) #altitude (#alt)
            #reminders #remind <title>
            #open <https://url> #navigate <destination> #alert <text> #notify <text>
            """
        } else {
            response = nil
        }

        if let response, !response.isEmpty, assistantChatIds.contains(message.chatId),
           required.allSatisfy(isConsented) {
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
                // A rapid error → connecting → error retry can be coalesced by Compose.
                if visibleChatAgent != nil && !chatSuspended { chat.fail(result.message) }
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
        let generation = connectionGeneration
        let timeoutMs = payload["timeoutMs"] as? Int ?? 25000
        Task { @MainActor in
            guard self.connectionGeneration == generation, self.nodeStatus == .connected else { return }
            let result: [String: Any]
            if invalidParams {
                result = ["error": "paramsJSON must contain a JSON object", "code": "INVALID_PARAMS"]
            } else {
                result = await self.executeNodeCommand(command, params: params, timeoutMs: timeoutMs)
            }
            guard self.connectionGeneration == generation, self.nodeStatus == .connected else { return }
            // A health read can finish after the user withdraws sharing consent.
            var outgoing = result
            if let denial = AgentTrustPolicy.consentDenial(requiring: AgentTrustPolicy.requiredConsents(for: command), isConsented: self.isConsented) {
                outgoing = ["error": denial, "code": "PERMISSION_DENIED"]
            }
            let envelope = OpenClawInvocation.resultEnvelope(id: id, nodeId: nodeId, result: outgoing)
            self.sendNodeFrame(["type": "req", "id": UUID().uuidString, "method": "node.invoke.result", "params": envelope])
        }
    }

    private func weatherResult() async -> [String: Any] {
        let denied = ["error": "Enable Location and Weather in Settings.", "code": "PERMISSION_DENIED"]
        guard isConsented(.location), allowForecast else { return denied }
        let forecast = await PlatformSensors.forecast()
        guard isConsented(.location), allowForecast else { return denied }
        if forecast.isEmpty { return ["error": "Location or forecast unavailable.", "code": "UNAVAILABLE"] }
        return ["summary": forecast]
    }

    private func executeNodeCommand(_ command: String, params: [String: Any], timeoutMs: Int) async -> [String: Any] {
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
        if let kind = DeviceAction.Kind(rawValue: command), DeviceAction.Kind.android.contains(kind) {
            do {
                let message = try await openAction(DeviceAction(kind: kind, parameters: params), timeoutMs: timeoutMs)
                return ["ok": true, "message": message]
            } catch let failure as ActionFailure {
                recordAudit(failure.code + " " + command)
                return failure.result
            } catch { return ActionFailure.unavailable.result }
        }
        switch command {
        case "battery.get":
            guard let b = PlatformSensors.batterySummary() else { return ["error": "battery unavailable"] }
            return ["battery": b]
        case "location.get":
            guard let loc = PlatformSensors.lastKnownLocation() else { return ["error": "location unavailable"] }
            return ["lat": loc.lat, "lon": loc.lon]
        case "health.snapshot":
            return ["json": await PlatformSensors.healthJsonSnapshot()]
        case "heart.get":
            guard let hr = await PlatformSensors.latestHeartRateBpm() else { return ["error": "no recent heart rate"] }
            return ["bpm": hr]
        case "steps.get":
            guard let steps = await PlatformSensors.todaySteps() else { return ["error": "no step data"] }
            return ["steps": steps]
        case "sleep.get":
            guard let summary = await PlatformSensors.sleepSummary() else { return ["error": "no sleep data"] }
            return ["summary": summary]
        case "workout.get":
            guard let summary = await PlatformSensors.workoutSummary() else { return ["error": "no workout data"] }
            return ["summary": summary]
        case "weather.get": return await weatherResult()
        case "calendar.get":
            let availability = await PlatformSensors.calendarAvailability()
            guard isConsented(.calendar) else {
                return ["error": "Calendar access disabled", "code": "PERMISSION_DENIED"]
            }
            return availability.nodeResponse
        case "device.status":
            var status: [String: Any] = [
                "platform": platformName, "app": "AgentOnDemand",
                "talk": TalkConnectTimings.shared.snapshot(),
                "telegram": ["build": AppBuildInfo.sourceStamp, "auth": telegramAuthState.rawValue,
                             "connection": telegramConnection]
            ]
            if let battery = PlatformSensors.batterySummary() { status["battery"] = battery }
            return status
        case "device.info":
            return [
                "platform": platformName,
                "model": PlatformSensors.deviceModel(),
                "app": "AgentOnDemand",
                "session": sessionId,
                "talk": TalkConnectTimings.shared.snapshot(),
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

    // Only the visible phone conversation owns the text operator socket.
    // Node commands and live voice have independent connections.
    func showPhoneChat(_ agentID: String) {
        visibleChatAgent = agentID
        if !chatSuspended { openChat(agentID: agentID) }
    }

    func hidePhoneChat(_ agentID: String) {
        guard visibleChatAgent == agentID else { return }
        visibleChatAgent = nil
        chat.close()
    }

    func suspendPhoneChat() {
        guard !isWatch else { return }
        chatSuspended = true
        if visibleChatAgent != nil { chat.suspend() }
    }

    func resumePhoneChat() {
        guard chatSuspended else { return }
        chatSuspended = false
        if let agentID = visibleChatAgent { openChat(agentID: agentID) }
    }

    func phoneChatStatusChanged(_ agentID: String) {
        guard visibleChatAgent == agentID, !chatSuspended else { return }
        if nodeStatus == .connected { openChat(agentID: agentID) }
        else if nodeStatus == .pending || nodeStatus == .error { chat.fail(nodeLastEvent) }
    }

    func reconnectPhoneChat(_ agentID: String) {
        guard visibleChatAgent == agentID, !chatSuspended else { return }
        switch nodeStatus {
        case .idle, .error: startNode()
        case .connected: openChat(agentID: agentID)
        case .pending: chat.fail(nodeLastEvent)
        case .connecting: break
        }
    }

    func openChat(agentID: String) {
        guard !chatSuspended else { return }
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
        chat.start(agentID: agentID, client: PlatformWebSocket(), writable: writable, gateway: voiceGatewayIdentity, parameters: { [weak self] nonce in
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

    var voiceGatewayIdentity: String { gatewayURL + "|" + remoteURL }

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

    let turn = VoiceTurn()

    // The Android Compose bridge observes AppViewModel, not nested AgentCore
    // objects. Publish the control state even when the mic receives silence.
    struct TurnState {
        var latched = false
        var sending = false
        var autoSend = false
        var level = 0.0
    }
    private(set) var turnState = TurnState()

    private func observeTurn() {
        turnState = withObservationTracking {
            TurnState(latched: turn.latched, sending: turn.sending, autoSend: turn.autoSend, level: turn.level)
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeTurn() }
        }
    }

    private(set) var conversationAgentID: String?
    private(set) var inputMode: ConversationInput = .handsFree
    @ObservationIgnored private var voiceGeneration = UUID()
    @ObservationIgnored private var earlyLiveAudio = EarlyLiveAudio()
    @ObservationIgnored private var chimeRepeat: DispatchWorkItem?
    @ObservationIgnored private var playingChime = false
    private var releaseTimeout: DispatchWorkItem?
    var sendWhenReady: Bool { voiceState == .connecting && inputMode == .released }
    var callActive: Bool { voiceState == .live || voiceState == .connecting }

    func beginConversation(agentID: String, holding: Bool) {
        guard !turn.sending, !sendWhenReady else { return }
        if callActive {
            guard conversationAgentID == agentID, inputMode == .released else { return }
            setInput(holding ? .held : .handsFree)
        } else {
            startVoice(agentID: agentID, holding: holding)
        }
    }

    func releaseHold() {
        guard inputMode == .held else { return }
        setInput(.released)
    }

    func toggleMute() {
        guard !inputMode.pushToTalk else { return }
        setInput(inputMode == .muted ? .handsFree : .muted)
    }

    private func setInput(_ mode: ConversationInput) {
        guard callActive, inputMode != mode else { return }
        releaseTimeout?.cancel()
        releaseTimeout = nil
        inputMode = mode
        voiceRelay?.setLocalLive(filterLocalLive && mode == .handsFree)
        if isAgentSpeaking && mode == .handsFree { voiceRelay?.playbackResumed() }
        if !mode.captures { turn.updateLevel(0) }
        lastVoiceActivityAt = Date()
        let error = PlatformAudio.setCapture(mode.captures)
        guard error.isEmpty else { failVoice(error); return }
        guard !mode.captures else { return }
        if voiceState == .connecting {
            // A released turn stays in VoiceTurn until ready. Muting discards unsent Live audio.
            if mode == .muted { earlyLiveAudio = EarlyLiveAudio(sampleRate: voiceRelay == nil ? 16000 : 24000) }
            return
        }
        if mode == .released { submitTurn() }
        else if let voiceRelay { voiceRelay.finishInputTurn() }
        else { customVoiceWS?.sendData(ConversationInput.silence(sampleRate: 16000)) }
    }

    private func submitTurn() {
        turn.submit(to: voiceRelay) { customVoiceWS?.sendData($0) }
        if voiceState == .live { expireReleasedCall() }
    }

    private func expireReleasedCall() {
        let timeout = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                guard let self, self.voiceState == .live, self.inputMode == .released else { return }
                if self.isAgentSpeaking { self.expireReleasedCall() } else { self.stopVoice() }
            }
        }
        releaseTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 120, execute: timeout)
    }

    func startVoice(agentID: String? = nil, holding: Bool = false) {
        guard !callActive, recordingChat == nil else { return }
        PlatformTelegram.stopPlaying()
        stopVoice()
        TalkConnectTimings.shared.begin(agentID == nil ? "talk" : "conversation", holding ? "hold" : "hands-free")
        conversationAgentID = agentID
        inputMode = holding ? .held : .handsFree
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
        TalkConnectTimings.shared.finish("stopped")
        conversationAgentID = nil
        endVoice()
        voiceState = .idle
    }

    private func endVoice() {
        voiceGeneration = UUID()
        chimeRepeat?.cancel()
        chimeRepeat = nil
        playingChime = false
        earlyLiveAudio = EarlyLiveAudio()
        turn.reset()
        inputMode = .handsFree
        releaseTimeout?.cancel()
        releaseTimeout = nil
        voiceTimeoutWork?.cancel(); voiceTimeoutWork = nil
        PlatformAudio.stop()
        voiceRelay?.close(); voiceRelay = nil
        customVoiceWS?.close(); customVoiceWS = nil
        scheduledAudio = 0
        playedAudio = 0
        playbackMarks.removeAll()
        isAgentSpeaking = false
        isThinking = false
        resetSpokenProgress()
    }

    private func resetSpokenProgress() {
        spokenSeconds = 0
        pendingAudibleSeconds.removeAll()
    }

    private func failVoice(_ message: String) {
        TalkConnectTimings.shared.finish("failed")
        voiceLastError = message
        endVoice()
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
        let relay = OpenClawTalkRelay(agentId: conversationAgentID ?? defaultAgentId, model: selectedModel.modelID,
                                      provider: selectedModel.provider, inConversation: conversationAgentID != nil,
                                      client: transport) { [weak self] nonce in
            guard let self, let cred else { return nil }
            return self.operatorParameters(nonce: nonce, auth: cred, scopes: selectedModel.scopes)
        }
        voiceRelay = relay
        relay.setLocalLive(filterLocalLive && inputMode == .handsFree)
        relay.onThinking = { [weak self, weak relay] active in
            Task { @MainActor in
                guard let self, let relay, self.voiceRelay === relay else { return }
                self.isThinking = active
                self.lastVoiceActivityAt = Date()
            }
        }
        relay.onAuthenticated = { [weak self, weak relay] token in
            Task { @MainActor in
                guard let self, let relay, self.voiceRelay === relay else { return }
                TalkConnectTimings.shared.mark("gateway authenticated")
                self.saveVoiceToken(token, gatewayIdentity: gwId)
            }
        }
        relay.onReady = { [weak self, weak relay] contract in
            Task { @MainActor in
                guard let self, let relay, self.voiceRelay === relay, self.voiceState == .connecting else { return }
                self.activeVoiceModel = contract.model
                self.voiceConnected()
            }
        }
        relay.onAudio = { [weak self, weak relay] data in
            Task { @MainActor in
                guard let self, let relay, self.voiceRelay === relay, self.voiceState == .live else { return }
                self.scheduledAudio += 1
                self.pendingAudibleSeconds[self.scheduledAudio] = SpokenTranscript.audibleSeconds(pcm16: data, sampleRate: 24000)
                self.isAgentSpeaking = true
                self.lastVoiceActivityAt = Date()
                PlatformAudio.playBase64(data.base64EncodedString(), sequence: self.scheduledAudio)
            }
        }
        relay.onClear = { [weak self, weak relay] in
            Task { @MainActor in
                guard let self, let relay, self.voiceRelay === relay else { return }
                self.playingChime = false
                PlatformAudio.clearPlayback()
                self.playedAudio = self.scheduledAudio
                for mark in self.playbackMarks { relay.acknowledgeMark(mark.name) }
                self.playbackMarks.removeAll()
                self.isAgentSpeaking = false
                self.resetSpokenProgress()
            }
        }
        relay.onMark = { [weak self, weak relay] name in
            Task { @MainActor in
                guard let self, let relay, self.voiceRelay === relay else { return }
                guard self.playbackMarks.count < 256 else {
                    self.failVoice("Voice playback acknowledgements fell behind. Please reconnect.")
                    return
                }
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
        guard startVoiceAudio(isTalk: true) else { return }
        TalkConnectTimings.shared.mark("dialing gateway")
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
        let targetID = conversationAgentID ?? defaultAgentId
        if !targetID.isEmpty { items.append(URLQueryItem(name: "agent", value: targetID)) }
        comps.queryItems = items
        guard let url = comps.url else { failVoice("Invalid custom voice URL."); return }

        let client = PlatformWebSocket()
        customVoiceWS = client
        client.onOpen = { [weak self, weak client] in
            Task { @MainActor in
                guard let self, let client, self.customVoiceWS === client, self.voiceState == .connecting else { return }
                self.voiceTimeoutWork?.cancel(); self.voiceTimeoutWork = nil
                self.voiceConnected()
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
        guard startVoiceAudio(isTalk: false) else { return }
        TalkConnectTimings.shared.mark("dialing custom voice")
        voiceTimeoutWork = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 15, execute: timeout)
        client.connect(url: url, headers: url.scheme == "wss" ? cfHeaders : [])
    }

    /// The relay only accepts 24 kHz PCM16. The custom socket takes 16 kHz input.
    /// Open the mic once, before the handshake, and keep it open across readiness.
    private func startVoiceAudio(isTalk: Bool) -> Bool {
        let generation = voiceGeneration
        let inputRate = isTalk ? 24000 : 16000
        earlyLiveAudio = EarlyLiveAudio(sampleRate: inputRate)
        let error = PlatformAudio.start(
            inputRate: inputRate, outputRate: 24000,
            onCaptured: { [weak self] b64, rms in
                Task { @MainActor in
                    guard let self, self.voiceGeneration == generation else { return }
                    self.handleCapturedAudio(base64: b64, rms: rms, sampleRate: inputRate)
                }
            },
            onPlaybackDone: { [weak self] seq in
                Task { @MainActor in
                    guard let self, self.voiceGeneration == generation else { return }
                    self.handlePlaybackDone(sequence: seq)
                }
            },
            onInterrupted: { [weak self] message in
                Task { @MainActor in
                    guard let self, self.voiceGeneration == generation else { return }
                    self.failVoice(message)
                }
            }
        )
        guard error.isEmpty else { failVoice(error); return false }
        TalkConnectTimings.shared.mark("audio ready")
        playConnectChime()
        return true
    }

    private func playConnectChime() {
        if chimeRepeat == nil || !inputMode.captures {
            // Sequence zero is local playback. Agent audio and marks start at one.
            playingChime = true
            PlatformAudio.playBase64(TalkChime.pcm.base64EncodedString(), sequence: 0)
        }
        let generation = voiceGeneration
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                guard let self, self.voiceGeneration == generation, self.voiceState == .connecting else { return }
                self.playConnectChime()
            }
        }
        chimeRepeat = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: work)
    }

    private func voiceConnected() {
        TalkConnectTimings.shared.finish("ready")
        chimeRepeat?.cancel()
        chimeRepeat = nil
        lastVoiceActivityAt = Date()
        voiceState = .live
        if inputMode == .released { submitTurn() }
        else if inputMode == .handsFree {
            for chunk in earlyLiveAudio.takeChunks() { sendLiveAudio(chunk) }
        }
    }

    private func handleCapturedAudio(base64: String, rms: Double, sampleRate: Int) {
        guard callActive, inputMode.captures,
              let data = Data(base64Encoded: base64), !data.isEmpty else { return }
        turn.updateLevel(rms)
        if inputMode == .held {
            switch turn.capture(data, rms: rms, sampleRate: sampleRate) {
            case .keepListening: break
            case .send: releaseHold()
            case .tooLong: failVoice("Recording reached one minute. Try a shorter message.")
            case .noSpeech: failVoice("No speech detected. Tap to try again.")
            }
            return
        }
        // Keep the local Live voice detector from opening a turn on our own bell.
        if playingChime && voiceRelay != nil && talkModel == .local && filterLocalLive { return }
        if voiceState == .connecting {
            earlyLiveAudio.append(data)
            return
        }
        if autoStopOnSilence {
            if rms > 0.02 {
                lastVoiceActivityAt = Date()
            } else if !isAgentSpeaking, !isThinking, Date().timeIntervalSince(lastVoiceActivityAt) > silenceTimeout {
                stopVoice()
                return
            }
        }
        sendLiveAudio(data)
    }

    private func sendLiveAudio(_ data: Data) {
        if let voiceRelay { voiceRelay.appendLiveAudio(data) }
        else { customVoiceWS?.sendData(data) }
    }

    private func handlePlaybackDone(sequence: Int) {
        if sequence == 0 { playingChime = false; return }
        playedAudio = max(playedAudio, sequence)
        for played in pendingAudibleSeconds.keys.filter({ $0 <= sequence }) {
            spokenSeconds += pendingAudibleSeconds.removeValue(forKey: played) ?? 0
        }
        if playedAudio >= scheduledAudio {
            isAgentSpeaking = false
            voiceRelay?.playbackDrained()
        }
        flushPlayedMarks()
    }

    private func flushPlayedMarks() {
        let readyMarks = playbackMarks.filter { $0.after <= playedAudio }
        playbackMarks.removeAll { $0.after <= playedAudio }
        for mark in readyMarks { voiceRelay?.acknowledgeMark(mark.name) }
    }
}
