//
//  OpenClawNodeService.swift
//  ClawWatch iOS
//
//  Registers the phone as a first-class OpenClaw *node*, so the agent can
//  query the device directly (location, health, battery) instead of over
//  Telegram. Mirrors OpenClaw's own node handshake: a persistent
//  Curve25519 (Ed25519) device identity, a v3 signed connect over the
//  gateway WebSocket, then handling node.invoke.request events.
//

import Foundation
import CryptoKit
import CoreLocation
import Network
import AgentCore

@Observable
final class OpenClawNodeService: NSObject {

    static let shared = OpenClawNodeService()

    enum Status: String { case idle, connecting, pending, connected, error }
    var status: Status = .idle {
        didSet {
            if oldValue == .connected && status != .connected {
                Task { @MainActor in DeviceActionReview.shared.cancelGatewayRequest() }
            }
        }
    }
    var lastEvent: String = ""

    /// An agent advertised by the gateway (agents.list). `id` is the value the
    /// live-voice channel sends as ?agent=.
    struct OCAgent: Identifiable, Hashable {
        let id: String
        let name: String
    }
    /// Agents fetched from the gateway once connected (empty until then).
    var agents: [OCAgent] = []
    var agentsDefaultId: String = ""

    override init() {
        super.init()
        NSUbiquitousKeyValueStore.default.synchronize()
        NotificationCenter.default.addObserver(
            self, selector: #selector(iCloudConfigChanged),
            name: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
            object: NSUbiquitousKeyValueStore.default)
    }

    // iCloud supplies defaults for a new device. Once this device selects a
    // gateway, another device cannot redirect its active socket or credentials.
    @objc private func iCloudConfigChanged() {
        Task { @MainActor in
            guard !self.hasLocalRoute else { return }
            self.routeRevision += 1
            self.resumeIfEnabled()
        }
    }

    private let kv = NSUbiquitousKeyValueStore.default
    private var routeRevision = 0
    private var hasLocalRoute: Bool {
        UserDefaults.standard.object(forKey: "ocGatewayURL") != nil ||
        UserDefaults.standard.object(forKey: "ocRemoteURL") != nil
    }

    private func route(_ key: String) -> String {
        _ = routeRevision
        if hasLocalRoute { return UserDefaults.standard.string(forKey: key) ?? "" }
        return kv.string(forKey: key) ?? ""
    }

    private func saveRoute(_ key: String, _ value: String) {
        UserDefaults.standard.set(value, forKey: key)
        kv.set(value, forKey: key)
        kv.synchronize()
        routeRevision += 1
    }

    var gatewayURL: String {
        get { route("ocGatewayURL") }
        set { saveRoute("ocGatewayURL", newValue) }
    }
    var remoteURL: String {
        get { route("ocRemoteURL") }
        set { saveRoute("ocRemoteURL", newValue) }
    }
    /// True when the current/last connection went out over `remoteURL` (the
    /// tunnel) rather than the LAN — lets live voice pick its remote endpoint.
    private(set) var connectedViaRemote = false
    // Bind secrets to the selected route in the same Keychain record. iCloud
    // Keychain and iCloud KVS may deliver their updates in either order.
    private struct StoredSecret: Codable {
        let gateway: String
        let secret: String
    }

    // Keep a local copy of the last matching iCloud record. Pairing a phone
    // elsewhere must not take the Watch's gateway or tunnel credentials away.
    private func localCopy(_ key: String) -> String { "ocLocal." + key }

    func readSecret(_ key: String, synced: Bool = false) -> String {
        let value = KeychainService.migrateSecret(
            key: key, synchronizable: synced,
            legacyRead: {
                (synced ? self.kv.string(forKey: key) : nil) ?? UserDefaults.standard.string(forKey: key)
            }, legacyScrub: { self.scrubLegacy(key, synced: synced) })
        if value.isEmpty || value.hasPrefix("{") {
            let cached = synced ? KeychainService.loadString(forKey: localCopy(key)) : nil
            for candidate in [value, cached ?? ""] where !candidate.isEmpty {
                guard let record = try? JSONDecoder().decode(StoredSecret.self, from: Data(candidate.utf8)),
                      record.gateway == voiceGatewayIdentity else { continue }
                if synced && candidate != cached {
                    KeychainService.saveString(candidate, forKey: localCopy(key))
                }
                return record.secret
            }
            return ""
        }
        // Upgrade legacy Keychain entries once, preserving existing installations.
        guard hasGateway else { return "" }
        saveSecret(value, key: key, synced: synced)
        return value
    }

    private func scrubLegacy(_ key: String, synced: Bool) {
        if synced && kv.object(forKey: key) != nil {
            kv.removeObject(forKey: key)
            kv.synchronize()
        }
        UserDefaults.standard.removeObject(forKey: key)
    }

    func saveSecret(_ value: String, key: String, synced: Bool = false) {
        let record = StoredSecret(gateway: voiceGatewayIdentity, secret: value)
        guard let data = try? JSONEncoder().encode(record) else { return }
        let encoded = value.isEmpty ? "" : String(decoding: data, as: UTF8.self)
        if KeychainService.saveString(encoded, forKey: key, synchronizable: synced) {
            if synced { KeychainService.saveString(encoded, forKey: localCopy(key)) }
            scrubLegacy(key, synced: synced)
        }
    }

    var token: String {
        get { readSecret("ocGatewayToken", synced: true) }
        set { saveSecret(newValue, key: "ocGatewayToken", synced: true) }
    }

    var bootstrapToken: String {
        get { readSecret("ocBootstrapToken") }
        set { saveSecret(newValue, key: "ocBootstrapToken") }
    }

    var deviceToken: String {
        get { readSecret("ocDeviceToken") }
        set { saveSecret(newValue, key: "ocDeviceToken") }
    }

    /// The credential to authenticate with, preferring the strongest we have.
    private var activeCredential: String {
        if !deviceToken.isEmpty { return deviceToken }
        if !bootstrapToken.isEmpty { return bootstrapToken }
        return token
    }
    /// The connect-frame auth field name matching activeCredential.
    private var activeAuthField: String {
        if !deviceToken.isEmpty { return "deviceToken" }
        if !bootstrapToken.isEmpty { return "bootstrapToken" }
        return "token"
    }

    /// Decode a base64url setup code into its parts (no side effects).
    static func decodeSetupCode(_ raw: String) -> (url: String, bootstrapToken: String)? {
        OpenClawSetupCode.decode(raw)
    }

    /// Remote connections require TLS. Allow cleartext only for a local gateway.
    static func validGateway(_ value: String, remote: Bool = false) -> Bool {
        OpenClawNetworkPolicy.gatewayURL(value, remote: remote) != nil
    }

    var hasGateway: Bool { !gatewayURL.isEmpty || !remoteURL.isEmpty }
    let chat = OpenClawChat()
    private var bootstrapping = false
    private var grant: OpenClawOperatorGrant? {
        OpenClawOperatorGrant.load(KeychainService.load(key: "ocOperatorGrant"), gateway: voiceGatewayIdentity)
    }

    private func operatorAuth(for scope: String) -> (value: String, field: String)? {
        if let grant, grant.allows(scope) { return (grant.token, "deviceToken") }
        return token.isEmpty ? nil : (token, "token")
    }

    var controlURL: URL? { ChatPrivacy.dashboard(activeURL) }

    func openChat(agentID: String) {
        #if os(watchOS)
        // Chat runs over a WebSocket, which watchOS only allows during a call,
        // and the watch's voice-node grant has no write access.
        chat.fail("OpenClaw chat isn't available on a standalone watch yet. Use Talk.")
        return
        #endif
        guard status == .connected, let target = activeURL else {
            chat.fail("Connect to your gateway to open chat.")
            return
        }
        let writable = operatorAuth(for: "operator.write") != nil
        guard let auth = operatorAuth(for: writable ? "operator.write" : "operator.read") else {
            chat.fail("Pair with a new OpenClaw setup code or add a gateway token for chat access.")
            return
        }
        let scopes = writable ? ["operator.read", "operator.write"] : ["operator.read"]
        chat.start(agentID: agentID, client: WSClient(), writable: writable, gateway: voiceGatewayIdentity, parameters: { [weak self] nonce in
            self?.operatorParameters(nonce: nonce, credential: auth.value, authField: auth.field, scopes: scopes)
        }) { client in
            if let ep = discoveredEndpoint, let socket = client as? EndpointWebSocketTransport,
               (target.path.isEmpty || target.path == "/"), target.query == nil {
                socket.connect(endpoint: ep, tls: discoveredTls, headers: cfHeaders(for: target))
            } else {
                client.connect(url: target, headers: cfHeaders(for: target))
            }
        }
    }

    private func prepareReplacement() {
        stop(disableAutoConnect: false)
        resetVoiceAccess()
        KeychainService.delete(key: "ocOperatorGrant")
        activeURL = nil
        discoveredEndpoint = nil
        connectedViaRemote = false
        agents = []
        agentsDefaultId = ""
        deviceToken = ""
        bootstrapToken = ""
    }

    /// Apply the complete form only after validation. An edited address must never
    /// receive the previous gateway's device grant or an old tunnel fallback.
    @discardableResult
    func configureGateway(primary: String, remote: String, gatewayToken: String,
                          clientID: String, clientSecret: String) -> Bool {
        guard !primary.isEmpty || !remote.isEmpty,
              primary.isEmpty || Self.validGateway(primary),
              remote.isEmpty || Self.validGateway(remote, remote: true),
              clientID.isEmpty == clientSecret.isEmpty else { return false }
        let sameGateway = primary == gatewayURL && remote == remoteURL
        if !sameGateway {
            prepareReplacement()
        } else if gatewayToken != token {
            // Adding a Talk token must preserve a pending or approved node pairing.
            stop(disableAutoConnect: false)
            resetVoiceAccess()
        } else {
            stop(disableAutoConnect: false)
        }
        gatewayURL = primary
        remoteURL = remote
        token = gatewayToken
        CloudflareAccess.clientId = clientID
        CloudflareAccess.clientSecret = clientSecret
        guard token == gatewayToken, CloudflareAccess.clientId == clientID,
              CloudflareAccess.clientSecret == clientSecret else {
            lastEvent = "Could not save credentials. Unlock the device and try again."
            return false
        }
        start()
        return true
    }

    @discardableResult
    func applyPairing(url: String, bootstrapToken: String) -> Bool {
        guard Self.validGateway(url), !bootstrapToken.isEmpty else { return false }
        let changed = url != gatewayURL && url != remoteURL
        prepareReplacement()
        if changed {
            remoteURL = ""
            token = ""
            CloudflareAccess.clientId = ""
            CloudflareAccess.clientSecret = ""
        }
        let local = url == remoteURL ? gatewayURL : url
        let tunnel = remoteURL
        gatewayURL = local
        remoteURL = tunnel
        self.bootstrapToken = bootstrapToken
        guard self.bootstrapToken == bootstrapToken else {
            lastEvent = "Unable to save the setup code."
            return false
        }
        start()
        return true
    }

    @discardableResult
    func applySetupCode(_ raw: String) -> Bool {
        guard let (url, bt) = Self.decodeSetupCode(raw) else { return false }
        guard applyPairing(url: url, bootstrapToken: bt) else { return false }
        #if os(iOS)
        // A combined code pairs the watch too: hand its own token to the watch app.
        if let watchToken = OpenClawSetupCode.watchBootstrapToken(raw) {
            let sent = WatchBridge.shared.sendPairingToWatch(url: url, bootstrapToken: watchToken)
            logger.log(sent ? "Sent the watch its setup code" : "Setup code had a watch token but the watch app is not reachable")
        }
        #endif
        return true
    }

    func resumeIfEnabled() {
        guard isAutoConnect, !gatewayURL.isEmpty || !remoteURL.isEmpty,
              status == .idle || (status == .error && retryWork == nil && shouldReconnect) else { return }
        start()
    }

    /// A Watch should resume independently of the phone’s connection state.
    var isAutoConnect: Bool {
        get { UserDefaults.standard.bool(forKey: "ocAutoConnect") }
        set { UserDefaults.standard.set(newValue, forKey: "ocAutoConnect") }
    }

    #if os(watchOS)
    // A standalone watch pairs over OpenClaw's HTTPS watch transport, which only
    // accepts the canonical watch identity; a voice-node setup code hands it the
    // read and Talk operator grant (see OpenClawWatchHTTP).
    private let clientId = OpenClawWatchHTTP.clientId
    private let operatorClientId = OpenClawWatchHTTP.clientId
    #else
    // The phone identifies as the official iOS client, so a setup code's
    // bootstrap also hands off the operator grant Talk and chat use. OpenClaw
    // only does that handoff for openclaw-ios with an iOS-family platform and
    // device family.
    private let clientId = "openclaw-ios"
    private let operatorClientId = "openclaw-ios"   // official iOS client id
    #endif
    private let protocolVersion = 4
    #if os(iOS)
    private static let actionKinds = DeviceAction.Kind.iPhone
    #else
    private static let actionKinds = DeviceAction.Kind.common
    #endif
    #if os(watchOS)
    private let commands = OpenClawWatchHTTP.commands
    #else
    private let commands = [
        "health.snapshot", "location.get", "battery.get", "device.info", "device.status",
        "heart.get", "steps.get", "sleep.get", "workout.get",
        "calendar.get", "weather.get", "system.notify",
        // relayed to the watch over WatchConnectivity (watch-exclusive sensors)
        "watch.heart", "watch.temp", "watch.o2", "watch.rings", "watch.health",
    ] + OpenClawNodeService.actionKinds.map(\.rawValue)
    #endif

    private var ws: WSClient?

    /// The live Bonjour endpoint for a gateway on the local network.
    /// Ephemeral: rediscovered on reconnect and cleared on reset.
    private var discoveredEndpoint: NWEndpoint?
    private var discoveredTls = false
    /// The URL the node actually connected to (LAN or tunnel) — reused for the
    /// operator/agents.list connection so it follows the same transport.
    private var activeURL: URL?

    // While pending approval, redial on a timer so the node connects on its own
    // once the operator runs `openclaw devices approve` — no need to tap Connect.
    private var retryWork: DispatchWorkItem?
    private var connectTimeoutWork: DispatchWorkItem?
    private var pathMonitor: NWPathMonitor?
    private var lastPathState: (satisfied: Bool, isLocalInterface: Bool)?
    private var connectionGeneration = UUID()
    private var shouldReconnect = false
    private var reconnectAttempts = 0
    private var pendingRetries = 0
    private let maxPendingRetries = 40
    private let pendingRetryInterval: TimeInterval = 5

    private func schedulePendingRetry() {
        guard status == .pending, retryWork == nil, shouldReconnect else { return }
        guard pendingRetries < maxPendingRetries else {
            status = .error
            shouldReconnect = false
            lastEvent += " Tap Connect after approval."
            return
        }
        pendingRetries += 1
        scheduleRetry(after: pendingRetryInterval)
    }

    private func scheduleRetry(after delay: TimeInterval) {
        guard shouldReconnect, retryWork == nil else { return }
        let generation = connectionGeneration
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.shouldReconnect, self.connectionGeneration == generation else { return }
            self.retryWork = nil
            self.ws?.close(); self.ws = nil
            self.cancelWatchHTTP()
            self.discoveredEndpoint = nil
            self.dial()
        }
        retryWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func connectionLost(_ reason: String) {
        guard shouldReconnect else { return }
        connectTimeoutWork?.cancel(); connectTimeoutWork = nil
        ws?.close(); ws = nil
        cancelWatchHTTP()
        closeOperator()
        chat.fail("Gateway disconnected. Reconnect to check history.")
        status = .error
        let delay = min(30, pow(2, Double(min(reconnectAttempts, 5))))
        reconnectAttempts += 1
        lastEvent = "\(reason) — reconnecting in \(Int(delay))s"
        scheduleRetry(after: delay)
    }

    /// Cloudflare Access headers for the WebSocket upgrade, when configured.
    private func cfHeaders(for url: URL) -> [(String, String)] {
        url.scheme == "wss" && CloudflareAccess.isConfigured
            ? [("CF-Access-Client-Id", CloudflareAccess.clientId),
               ("CF-Access-Client-Secret", CloudflareAccess.clientSecret)]
            : []
    }
    private let logger = LoggerService(OpenClawNodeService.self)
    private let locationManager = CLLocationManager()

    #if os(watchOS)
    // Gateway identity (see clientId).
    private let platformName = OpenClawWatchHTTP.platform
    private let deviceFamilyName = OpenClawWatchHTTP.deviceFamily
    private let localPlatform = "watchos"
    private let defaultDisplayName = "AgentOnDemand Watch"
    #else
    private let platformName = "ios"
    private let deviceFamilyName = "iPhone"
    private let localPlatform = "ios"
    private let defaultDisplayName = "AgentOnDemand iPhone"
    #endif

    /// Friendly name shown in `openclaw nodes list` and the approval prompt.
    /// Local to each device (deliberately NOT iCloud-synced) so the phone and
    /// watch keep distinct names.
    var displayName: String {
        get { UserDefaults.standard.string(forKey: "ocDeviceName") ?? defaultDisplayName }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespaces)
            UserDefaults.standard.set(trimmed.isEmpty ? defaultDisplayName : trimmed, forKey: "ocDeviceName")
        }
    }

    // MARK: - Persistent device identity (Ed25519)

    private struct Identity { let privateKey: Curve25519.Signing.PrivateKey; let deviceId: String }

    private func loadOrCreateIdentity() -> Identity {
        let key = "ocNodePrivateKey"
        if let raw = KeychainService.load(key: key),
           let pk = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) {
            return Identity(privateKey: pk, deviceId: deviceId(pk.publicKey))
        }
        let pk = Curve25519.Signing.PrivateKey()
        _ = KeychainService.save(key: key, data: pk.rawRepresentation)
        return Identity(privateKey: pk, deviceId: deviceId(pk.publicKey))
    }

    private func deviceId(_ pub: Curve25519.Signing.PublicKey) -> String {
        OpenClawSigning.deviceId(for: pub)
    }

    private func base64url(_ data: Data) -> String {
        OpenClawSigning.base64url(data)
    }

    // Talk uses its own operator grant; a node token never authorizes voice.
    var voiceGatewayIdentity: String { gatewayURL + "|" + remoteURL }

    func voiceCredential() -> (value: String, field: String)? {
        if let data = KeychainService.load(key: "ocTalkDeviceToken"),
           let saved = try? JSONSerialization.jsonObject(with: data) as? [String: String],
           saved["gateway"] == voiceGatewayIdentity, let value = saved["token"], !value.isEmpty {
            return (value, "deviceToken")
        }
        return operatorAuth(for: "operator.talk")
    }

    func saveVoiceToken(_ token: String, gatewayIdentity: String) {
        guard voiceGatewayIdentity == gatewayIdentity,
              let data = try? JSONSerialization.data(withJSONObject: ["gateway": gatewayIdentity, "token": token]) else { return }
        _ = KeychainService.save(key: "ocTalkDeviceToken", data: data)
    }

    func resetVoiceAccess() {
        LiveVoiceService.shared.stop()
        KeychainService.delete(key: "ocTalkDeviceToken")
    }

    func voiceConnectParameters(nonce: String, credential: String, authField: String,
                                scopes: [String] = ["operator.talk"]) -> [String: Any]? {
        operatorParameters(nonce: nonce, credential: credential, authField: authField, scopes: scopes)
    }

    private func operatorParameters(nonce: String, credential: String, authField: String, scopes: [String]) -> [String: Any]? {
        let identity = loadOrCreateIdentity()
        let signedAt = Int64(Date().timeIntervalSince1970 * 1000)
        let payload = OpenClawSigning.v3Payload(
            deviceId: identity.deviceId, clientId: operatorClientId, mode: "ui", role: "operator",
            scopes: scopes, signedAtMs: signedAt, credential: credential, nonce: nonce,
            platform: platformName, deviceFamily: deviceFamilyName)
        guard let signature = try? identity.privateKey.signature(for: Data(payload.utf8)) else { return nil }
        return [
            "minProtocol": protocolVersion, "maxProtocol": protocolVersion,
            "client": ["id": operatorClientId, "displayName": displayName,
                       "version": "1.0.0", "platform": platformName, "deviceFamily": deviceFamilyName,
                       "mode": "ui", "instanceId": identity.deviceId],
            "role": "operator", "scopes": scopes,
            "device": ["id": identity.deviceId,
                       "publicKey": base64url(identity.privateKey.publicKey.rawRepresentation),
                       "signature": base64url(signature), "signedAt": signedAt, "nonce": nonce],
            "auth": [authField: credential],
        ]
    }

    /// Voice can start independently of the sensor node, including on a standalone Watch.
    func connectVoiceGateway(_ client: WebSocketTransport, isCurrent: @escaping () -> Bool,
                             failure: @escaping (String) -> Void) {
        func dial(_ url: URL, endpoint: NWEndpoint? = nil, tls: Bool = false) {
            guard isCurrent() else { return }
            if let endpointClient = client as? EndpointWebSocketTransport,
               let endpoint, (url.path.isEmpty || url.path == "/"), url.query == nil {
                endpointClient.connect(endpoint: endpoint, tls: tls, headers: tls ? cfHeaders(for: url) : [])
            } else {
                client.connect(url: url, headers: cfHeaders(for: url))
            }
        }
        if status == .connected, let activeURL {
            dial(activeURL, endpoint: discoveredEndpoint, tls: discoveredTls)
            return
        }
        let lan = OpenClawNetworkPolicy.gatewayURL(gatewayURL)
        let remote = OpenClawNetworkPolicy.gatewayURL(remoteURL, remote: true)
        if let lan, let host = lan.host, Self.isPrivateLANHost(host) {
            NodeDiscoveryService.shared.resolveEndpoint(for: lan) { endpoint, tls in
                if let endpoint, tls == (lan.scheme == "wss") { dial(lan, endpoint: endpoint, tls: tls) }
                else { dial(remote ?? lan) }
            }
        } else if let url = lan ?? remote {
            dial(url)
        } else {
            failure("Set an OpenClaw Gateway address in Agent settings before starting voice.")
        }
    }

    /// v3 signature payload, byte-identical to OpenClaw's buildDeviceAuthPayloadV3
    private func v3Payload(deviceId: String, signedAtMs: Int64, nonce: String) -> String {
        OpenClawSigning.v3Payload(
            deviceId: deviceId, clientId: clientId, mode: "node", role: "node",
            scopes: [], signedAtMs: signedAtMs, credential: activeCredential,
            nonce: nonce, platform: platformName, deviceFamily: deviceFamilyName)
    }

    // MARK: - Lifecycle

    func start() {
        guard status == .idle || status == .error else { return }
        retryWork?.cancel(); retryWork = nil
        connectTimeoutWork?.cancel(); connectTimeoutWork = nil
        ws?.close(); ws = nil
        cancelWatchHTTP()
        closeOperator()
        shouldReconnect = true
        if !hasLocalRoute && hasGateway {
            let local = gatewayURL, tunnel = remoteURL
            UserDefaults.standard.set(local, forKey: "ocGatewayURL")
            UserDefaults.standard.set(tunnel, forKey: "ocRemoteURL")
        }
        isAutoConnect = true
        reconnectAttempts = 0
        pendingRetries = 0
        // Re-resolve the LAN endpoint on every fresh connect so home↔away
        // switching is reliable (a stale endpoint from home won't connect away
        // and would otherwise block the tunnel fallback).
        discoveredEndpoint = nil
        startPathMonitor()
        dial()
    }

    private func startPathMonitor() {
        guard pathMonitor == nil else { return }
        let monitor = NWPathMonitor()
        pathMonitor = monitor
        monitor.pathUpdateHandler = { [weak self, weak monitor] path in
            guard let monitor, self?.pathMonitor === monitor else { return }
            let satisfied = path.status == .satisfied
            let isLocal = path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet)
            self?.handleNetworkPathChange(satisfied: satisfied, isLocalInterface: isLocal)
        }
        monitor.start(queue: .main)
    }

    private func stopPathMonitor() {
        pathMonitor?.cancel()
        pathMonitor = nil
        lastPathState = nil
    }

    /// Re-evaluate LAN vs Cloudflare Tunnel immediately when Wi-Fi ↔ Cellular
    /// changes or connectivity returns, instead of waiting for a dead socket.
    func handleNetworkPathChange(satisfied: Bool, isLocalInterface: Bool) {
        let current = (satisfied: satisfied, isLocalInterface: isLocalInterface)
        guard let previous = lastPathState else {
            lastPathState = current
            return
        }
        guard previous.satisfied != current.satisfied || previous.isLocalInterface != current.isLocalInterface else {
            return
        }
        lastPathState = current
        guard shouldReconnect, satisfied else { return }

        let recoveredConnectivity = !previous.satisfied && current.satisfied
        let interfaceChanged = previous.isLocalInterface != current.isLocalInterface
        let hasFailover = !remoteURL.isEmpty && (URL(string: gatewayURL)?.host.map(Self.isPrivateLANHost) ?? false)

        let shouldRedial: Bool
        switch status {
        case .error, .connecting:
            shouldRedial = recoveredConnectivity || interfaceChanged
        case .connected:
            shouldRedial = interfaceChanged && (hasFailover || (!current.isLocalInterface && !connectedViaRemote))
        case .idle, .pending:
            shouldRedial = false
        }
        guard shouldRedial else { return }

        retryWork?.cancel(); retryWork = nil
        connectTimeoutWork?.cancel(); connectTimeoutWork = nil
        ws?.close(); ws = nil
        cancelWatchHTTP()
        closeOperator()
        discoveredEndpoint = nil
        reconnectAttempts = 0
        lastEvent = current.isLocalInterface
            ? "Network changed to Wi-Fi — rechecking gateway…"
            : "Network changed to Cellular — switching route…"
        dial()
    }

    private func dial() {
        let lan = OpenClawNetworkPolicy.gatewayURL(gatewayURL)
        let remote = OpenClawNetworkPolicy.gatewayURL(remoteURL, remote: true)
        guard lan != nil || remote != nil else {
            shouldReconnect = false
            status = .error
            lastEvent = gatewayURL.isEmpty ? "No gateway URL set" : "Bad gateway URL: \(gatewayURL)"
            return
        }
        connectionGeneration = UUID()
        let generation = connectionGeneration
        status = .connecting
        gotChallenge = false
        connectTimeoutWork?.cancel()
        let timeout = DispatchWorkItem { [weak self] in
            guard let self, self.connectionGeneration == generation, self.status == .connecting else { return }
            self.connectionLost("Gateway connection timed out")
        }
        connectTimeoutWork = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 15, execute: timeout)
        connectedViaRemote = false
        bootstrapping = false

        #if os(watchOS)
        // watchOS blocks WebSockets and Bonjour outside a call (TN3135), so the
        // watch node uses HTTPS, preferring the tunnel over a private LAN address.
        if let lan, let host = lan.host, Self.isPrivateLANHost(host), let remote {
            connectedViaRemote = true
            openWatchHTTP(url: remote)
        } else if let url = lan ?? remote {
            connectedViaRemote = lan == nil
            openWatchHTTP(url: url)
        }
        return
        #endif

        // Already hold a live LAN Bonjour endpoint → use it (fast home path).
        if discoveredEndpoint != nil, let lan {
            openWebSocket(url: lan); return
        }

        // Discover the LAN gateway before selecting the local or tunnel route.
        if let lan, let host = lan.host, Self.isPrivateLANHost(host) {
            lastEvent = "Finding \(host) on the network…"
            NodeDiscoveryService.shared.resolveEndpoint(for: lan) { [weak self] ep, tls in
                guard let self, self.status == .connecting, self.connectionGeneration == generation else { return }
                if let ep, tls == (lan.scheme == "wss") {
                    self.discoveredEndpoint = ep; self.discoveredTls = tls
                    self.openWebSocket(url: lan)
                } else if let remote {
                    self.connectedViaRemote = true
                    self.lastEvent = "Not on home network — using tunnel \(remote.host ?? "")…"
                    self.openWebSocket(url: remote)
                } else {
                    self.openWebSocket(url: lan)   // last resort; will surface the error
                }
            }
            return
        }

        // LAN URL is a public host (or none) → dial it, else the tunnel.
        if let lan {
            openWebSocket(url: lan)
        } else if let remote {
            connectedViaRemote = true
            openWebSocket(url: remote)
        }
    }

    /// True for hosts on the local network (private IPv4 or an mDNS `.local`
    /// name), where Bonjour discovery can establish whether we are at home.
    static func isPrivateLANHost(_ host: String) -> Bool {
        OpenClawNetworkPolicy.isPrivateLANHost(host)
    }

    private func openWebSocket(url: URL) {
        // Remember the actual target so the operator (agents.list) connection
        // follows the same transport — LAN endpoint or tunnel URL, not always
        // the raw LAN IP in gatewayURL (which iOS aborts when we're on tunnel).
        activeURL = url

        // Debug: show exactly what we're dialing + which credential/headers.
        let cred = deviceToken.isEmpty ? (bootstrapToken.isEmpty ? "raw-token" : "bootstrap") : "device-token"
        let cf = cfHeaders(for: url).isEmpty ? "" : " +CF-Access"
        let via = discoveredEndpoint != nil ? "endpoint" : "\(url.host ?? "?"):\(url.port ?? 0)"
        lastEvent = "Dialing \(via) [\(cred)]\(cf)"

        let client = WSClient()
        let generation = connectionGeneration
        ws = client
        client.onOpen = { [weak self] in
            guard let self, self.connectionGeneration == generation, self.status == .connecting else { return }
            self.lastEvent = "Socket open — awaiting challenge"
        }
        client.onWaiting = { [weak self] reason in
            guard let self, self.connectionGeneration == generation else { return }
            if self.status == .connected {
                self.connectionLost("Connection unavailable: \(reason)")
            } else if self.status == .connecting {
                self.lastEvent = "Waiting (route not ready): \(reason)"
            }
        }
        client.onText = { [weak self] text in
            guard let self, self.connectionGeneration == generation else { return }
            self.handleFrame(text)
        }
        client.onClose = { [weak self] reason in
            guard let self, self.connectionGeneration == generation else { return }
            switch self.status {
            case .idle:
                return
            case .pending:
                // Expected: the gateway drops us until the device is approved.
                // Keep the "waiting for approval" state and retry automatically
                // instead of flipping to an error.
                self.schedulePendingRetry()
            case .error:
                // A gateway verdict (bootstrap expired, rejected, …) already set
                // a specific message. The socket then closes — don't clobber the
                // real reason with a generic "closed / socket 57" line.
                return
            default:
                let stage = self.gotChallenge ? "after handshake" : "before handshake"
                self.connectionLost("Closed \(stage): \(reason ?? "connection closed")")
            }
        }
        if let ep = discoveredEndpoint, (url.path.isEmpty || url.path == "/"), url.query == nil {
            client.connect(endpoint: ep, tls: discoveredTls, headers: discoveredTls ? cfHeaders(for: url) : [])
        } else {
            client.connect(url: url, headers: cfHeaders(for: url))
        }
    }

    /// Debug: whether we ever received connect.challenge (i.e. the WebSocket
    /// upgrade actually completed) before a failure.
    private var gotChallenge = false

    func stop(disableAutoConnect: Bool = true) {
        chat.close()
        shouldReconnect = false
        if disableAutoConnect { isAutoConnect = false }
        connectionGeneration = UUID()
        stopPathMonitor()
        retryWork?.cancel(); retryWork = nil
        connectTimeoutWork?.cancel(); connectTimeoutWork = nil
        ws?.close()
        ws = nil
        cancelWatchHTTP()
        closeOperator()
        status = .idle
    }

    /// Wipe all OpenClaw + voice setup and this device's identity, and
    /// disconnect. Use when a half-finished setup is in a bad state. The
    /// gateway will treat this device as new (needs re-approval) next connect.
    func resetSetup() {
        stop()
        LiveVoiceService.shared.stop()
        let keys = [
            "ocGatewayURL", "ocRemoteURL", "ocGatewayToken", "ocAutoConnect", "ocDeviceName",
            "ocBootstrapToken", "ocDeviceToken",
            "liveVoiceEndpoint", "liveVoiceRemote", "liveVoiceToken", "liveVoiceDefaultAgent",
            "liveVoiceAgentMap", "liveVoiceAutoStop", "liveVoiceSilenceTimeout",
            "liveVoiceBackend", "liveVoiceTalkModel", "liveVoiceTalkAutoStop",
            "cfAccessClientId", "cfAccessClientSecret",
        ]
        for key in keys {
            UserDefaults.standard.removeObject(forKey: key)
            NSUbiquitousKeyValueStore.default.removeObject(forKey: key)
        }
        NSUbiquitousKeyValueStore.default.synchronize()
        routeRevision += 1
        KeychainService.delete(key: "ocNodePrivateKey")   // new identity next time
        KeychainService.delete(key: "ocTalkDeviceToken")
        KeychainService.delete(key: "ocOperatorGrant")
        KeychainService.delete(key: "ocBootstrapToken")
        KeychainService.delete(key: "ocDeviceToken")
        for key in ["ocGatewayToken", "cfAccessClientId", "cfAccessClientSecret"] {
            KeychainService.delete(key: localCopy(key))
            KeychainService.delete(key: key, synchronizable: true)
        }
        KeychainService.delete(key: "liveVoiceToken", synchronizable: true)
        discoveredEndpoint = nil
        agents = []
        agentsDefaultId = ""
        status = .idle
        lastEvent = "Reset — reconfigure and re-approve on the gateway"
    }


    private func handleFrame(_ text: String) {
        guard let obj = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
        else { return }
        let type = obj["type"] as? String

        if type == "event", let event = obj["event"] as? String {
            if event == "connect.challenge",
               let payload = obj["payload"] as? [String: Any],
               let nonce = payload["nonce"] as? String {
                gotChallenge = true
                sendConnect(nonce: nonce)
            } else if event == "node.invoke.request", status == .connected,
                      let payload = obj["payload"] as? [String: Any] {
                handleInvoke(payload) { [weak self] params in
                    self?.send(type: "req", body: ["id": UUID().uuidString, "method": "node.invoke.result", "params": params])
                }
            }
        } else if type == "res", let id = obj["id"] as? String, id == "connect", status == .connecting {
            connectTimeoutWork?.cancel(); connectTimeoutWork = nil
            if (obj["ok"] as? Bool) == true {
                status = .connected
                reconnectAttempts = 0
                retryWork?.cancel(); retryWork = nil
                pendingRetries = 0
                lastEvent = "Connected as node"
                let payload = obj["payload"] as? [String: Any]
                let auth = payload?["auth"] as? [String: Any]
                let issued = (auth?["deviceToken"] as? String)
                    ?? (auth?["token"] as? String)
                    ?? (payload?["deviceToken"] as? String)
                    ?? ((payload?["device"] as? [String: Any])?["token"] as? String)
                if let issued, !issued.isEmpty {
                    deviceToken = issued
                    if deviceToken == issued { bootstrapToken = "" }
                }
                if let handoff = OpenClawOperatorGrant.handoff(auth: auth, gateway: voiceGatewayIdentity,
                                                              bootstrap: bootstrapping, url: activeURL),
                   let data = try? JSONEncoder().encode(handoff) {
                    _ = KeychainService.save(key: "ocOperatorGrant", data: data)
                }
                fetchAgents()
            } else {
                let result = OpenClawPairing.rejection(obj["error"] as? [String: Any] ?? [:])
                lastEvent = result.message
                if result.expired { bootstrapToken = "" }
                if result.pending {
                    status = .pending
                    schedulePendingRetry()
                } else {
                    shouldReconnect = false
                    status = .error
                }
            }
        } else if type == "res", let ok = obj["ok"] as? Bool, ok == false,
                  (obj["id"] as? String) != "agents.list" {
            // Any other failed response — show it rather than swallow it.
            let msg = (obj["error"] as? [String: Any])?["message"] as? String
                ?? "\(obj["error"] ?? "error")"
            lastEvent = "Gateway: \(msg)"
        }
    }

    // MARK: - Agent roster
    //
    // agents.list requires a separate operator connection.
    private var operatorWS: WSClient?

    func fetchAgents() {
        guard operatorAuth(for: "operator.read") != nil else {
            lastEvent = "Node connected. Pair with operator access or add a gateway token for agent discovery."
            return
        }
        // Follow the transport the node used, including any path and query.
        let target = activeURL ?? URL(string: gatewayURL)
        closeOperator()
        let client = WSClient()
        operatorWS = client
        client.onText = { [weak self, weak client] text in
            guard let self, let client, self.operatorWS === client else { return }
            self.handleOperatorFrame(text)
        }
        if let ep = discoveredEndpoint, let target,
           (target.path.isEmpty || target.path == "/"), target.query == nil {
            client.connect(endpoint: ep, tls: discoveredTls, headers: discoveredTls ? cfHeaders(for: target) : [])
        } else if let target, target.scheme?.hasPrefix("ws") == true {
            client.connect(url: target, headers: cfHeaders(for: target))
        }
    }

    private func handleOperatorFrame(_ text: String) {
        guard let obj = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
        else { return }
        let type = obj["type"] as? String
        if type == "event", (obj["event"] as? String) == "connect.challenge",
           let payload = obj["payload"] as? [String: Any], let nonce = payload["nonce"] as? String {
            sendOperatorConnect(nonce: nonce)
        } else if type == "res", (obj["id"] as? String) == "connect" {
            if (obj["ok"] as? Bool) == true {
                sendOperator(body: ["id": "agents.list", "method": "agents.list", "params": [:]])
            } else {
                lastEvent = OpenClawPairing.rejection(obj["error"] as? [String: Any] ?? [:]).message
                closeOperator()
            }
        } else if type == "res", (obj["id"] as? String) == "agents.list" {
            handleAgentsList(obj)
            closeOperator()   // one-shot fetch
        }
    }

    private func sendOperatorConnect(nonce: String) {
        guard let auth = operatorAuth(for: "operator.read"),
              let params = operatorParameters(nonce: nonce, credential: auth.value, authField: auth.field,
                                              scopes: ["operator.read"]) else { closeOperator(); return }
        sendOperator(body: ["id": "connect", "method": "connect", "params": params])
    }

    private func sendOperator(body: [String: Any]) {
        var frame = body
        frame["type"] = "req"
        guard let data = try? JSONSerialization.data(withJSONObject: frame),
              let text = String(data: data, encoding: .utf8) else { return }
        operatorWS?.sendText(text)
    }

    private func closeOperator() {
        operatorWS?.close()
        operatorWS = nil
    }

    /// The agent whose display name matches a chat title (ignoring emoji,
    /// spacing and case) — so a Telegram chat named after an agent auto-routes
    /// to it without a manual per-chat toggle.
    func agent(forChatTitle title: String) -> OCAgent? {
        let t = OpenClawVoiceRouting.normalizeName(title)
        guard !t.isEmpty else { return nil }
        let matches = agents.filter { OpenClawVoiceRouting.normalizeName($0.name) == t }
        return matches.count == 1 ? matches[0] : nil
    }

    private func handleAgentsList(_ obj: [String: Any]) {
        guard (obj["ok"] as? Bool) != false else {
            let msg = (obj["error"] as? [String: Any])?["message"] as? String ?? "unavailable"
            lastEvent = "Agent list \(msg) — enter ids manually"
            return
        }
        // The envelope may arrive wrapped in `payload` or at the top level.
        let env = (obj["payload"] as? [String: Any]) ?? obj
        agentsDefaultId = (env["defaultId"] as? String) ?? (env["mainKey"] as? String) ?? ""
        let list = env["agents"] as? [[String: Any]] ?? []
        agents = list.compactMap { entry in
            guard let id = entry["id"] as? String else { return nil }
            let identity = entry["identity"] as? [String: Any]
            let base = (entry["name"] as? String)
                ?? (entry["identityName"] as? String)
                ?? (identity?["name"] as? String) ?? id
            let emoji = (entry["identityEmoji"] as? String) ?? (identity?["emoji"] as? String) ?? ""
            return OCAgent(id: id, name: emoji.isEmpty ? base : "\(emoji) \(base)")
        }
        // Adopt the gateway's default agent so live voice / system PTT is enabled
        // out of the box (no manual pick). Only when the user hasn't chosen one,
        // and only if the default id is actually in the roster.
        if LiveVoiceService.shared.defaultAgentId.isEmpty,
           !agentsDefaultId.isEmpty,
           agents.contains(where: { $0.id == agentsDefaultId }) {
            LiveVoiceService.shared.defaultAgentId = agentsDefaultId
        }
        lastEvent = agents.isEmpty
            ? "Connected — no agents configured"
            : "Loaded \(agents.count) agent\(agents.count == 1 ? "" : "s")"
    }

    // MARK: - Connect (signed)

    private func sendConnect(nonce: String) {
        let identity = loadOrCreateIdentity()
        let signedAtMs = Int64(Date().timeIntervalSince1970 * 1000)
        bootstrapping = activeAuthField == "bootstrapToken"
        let payload = v3Payload(deviceId: identity.deviceId, signedAtMs: signedAtMs, nonce: nonce)
        guard let signature = try? identity.privateKey.signature(for: Data(payload.utf8)) else {
            status = .error; return
        }
        let params: [String: Any] = [
            "minProtocol": protocolVersion,
            "maxProtocol": protocolVersion,
            "client": [
                "id": clientId,
                "displayName": displayName,
                "version": "1.0.0",
                "platform": platformName,
                "deviceFamily": deviceFamilyName,
                "mode": "node",
                "instanceId": identity.deviceId,
            ],
            "role": "node",
            "commands": commands,
            "device": [
                "id": identity.deviceId,
                "publicKey": base64url(identity.privateKey.publicKey.rawRepresentation),
                "signature": base64url(signature),
                "signedAt": signedAtMs,
                "nonce": nonce,
            ],
            "auth": [activeAuthField: activeCredential],
        ]
        send(type: "req", body: ["id": "connect", "method": "connect", "params": params])
    }

    // MARK: - Invoke handling

    private func handleInvoke(_ payload: [String: Any], reply: @escaping ([String: Any]) -> Void) {
        guard let id = payload["id"] as? String,
              let nodeId = payload["nodeId"] as? String,
              let command = payload["command"] as? String else { return }
        lastEvent = "Agent asked: \(command)"
        let generation = connectionGeneration
        var invokeParams: [String: Any] = [:]
        var invalidParams = false
        if let raw = payload["paramsJSON"], !(raw is NSNull) {
            if let text = raw as? String,
               let parsed = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] {
                invokeParams = parsed
            } else {
                invalidParams = true
            }
        }
        Task { @MainActor in
            guard self.connectionGeneration == generation, self.status == .connected else { return }
            let result: [String: Any]
            if invalidParams {
                result = ["error": "paramsJSON must contain a JSON object", "code": "INVALID_PARAMS"]
            } else {
                result = await runCommand(command, params: invokeParams, timeoutMs: payload["timeoutMs"] as? Int ?? 25000)
            }
            guard self.connectionGeneration == generation, self.status == .connected else { return }
            let params = Self.invocationResult(id: id, nodeId: nodeId, result: result)
            reply(params)
        }
    }

    /// Errors belong in the protocol envelope, not in a successful payload.
    static func invocationResult(id: String, nodeId: String, result: [String: Any]) -> [String: Any] {
        OpenClawInvocation.resultEnvelope(id: id, nodeId: nodeId, result: result)
    }

    @MainActor private func runCommand(_ command: String, params: [String: Any], timeoutMs: Int) async -> [String: Any] {
        // Consent gate: node commands honour the same per-category consent as
        // the Telegram #-command channel.
        guard AutoResponderStore.allowRequest() else {
            return ["error": "Rate limit reached, try again shortly", "code": "RATE_LIMITED"]
        }
        AutoResponderStore.audit(command: "node: " + command, chatId: 0)
        guard commands.contains(command) else {
            return ["error": "unsupported command \(command)", "code": "UNSUPPORTED_COMMAND"]
        }
        if let denial = AutoResponderStore.consentDenial(for: command) {
            return ["error": denial, "code": "PERMISSION_DENIED"]
        }
        if let kind = DeviceAction.Kind(rawValue: command), Self.actionKinds.contains(kind) {
            let generation = connectionGeneration
            do {
                let action = try DeviceAction(kind: kind, parameters: params)
                let review = DeviceActionReview.shared
                let mode = try await review.request(action, timeoutMs: timeoutMs)
                let message = try await SystemActionService.perform(action) {
                    self.connectionGeneration == generation && self.status == .connected
                        && review.canPerform(action, under: mode) && AutoResponderStore.consentDenial(for: command) == nil
                }
                AutoResponderStore.audit(command: (mode == .automatic ? "automatic " : "approved ") + command, chatId: 0)
                return ["ok": true, "message": message]
            } catch let failure as ActionFailure {
                AutoResponderStore.audit(command: failure.code + " " + command, chatId: 0)
                return failure.result
            } catch { return ActionFailure.unavailable.result }
        }
        switch command {
        case "battery.get":
            guard let battery = StatusDataService.buildBatteryStatus() else { return ["error": "battery unavailable"] }
            return ["battery": battery]
        case "location.get":
            if let loc = locationManager.location {
                return ["lat": loc.coordinate.latitude, "lon": loc.coordinate.longitude]
            }
            return ["error": "location unavailable"]
        case "health.snapshot":
            return ["json": await StatusDataService.buildJSONStatus()]
        case "heart.get":
            if let hr = await StatusDataService.getCurrentHeartRate() { return ["bpm": hr] }
            return ["error": "no recent heart rate"]
        case "steps.get":
            if let s = await StatusDataService.getTodaySteps() { return ["steps": s] }
            return ["error": "no step data"]
        case "sleep.get":
            guard let summary = await StatusDataService.buildSleepStatus() else { return ["error": "no sleep data"] }
            return ["summary": summary]
        case "workout.get":
            return ["summary": await StatusDataService.buildWorkoutStatus() ?? "no active workout"]
        case "calendar.get":
            if let avail = await StatusDataService.buildWorkAvailabilityStatus() {
                return ["summary": avail]
            }
            return ["summary": await StatusDataService.buildCalendarStatus() ?? "no events"]
        case "weather.get":
            guard let summary = await StatusDataService.buildWeatherStatus() else { return ["error": "weather unavailable"] }
            return ["summary": summary]
        case "system.notify":
            let text = params["text"] as? String ?? "Notification from your agent"
            AgentAlertService.raise(text, critical: params["critical"] as? Bool ?? false)
            return ["ok": true]
        case "device.status":
            var status: [String: Any] = ["platform": localPlatform, "app": "AgentOnDemand"]
            if let battery = StatusDataService.buildBatteryStatus() { status["battery"] = battery }
            status["telegram"] = TelegramDiagnostics.shared.nodeStatus()
            status["talk"] = TalkConnectTimings.shared.snapshot()
            return status
        case "device.info":
            return ["platform": localPlatform, "app": "AgentOnDemand", "session": AutoResponderStore.sessionId,
                    "talk": TalkConnectTimings.shared.snapshot()]
        default:
            #if os(iOS)
            // watch-exclusive sensors: relay to the watch over WatchConnectivity
            if command.hasPrefix("watch.") {
                return await WatchBridge.shared.fetchFromWatch(command)
            }
            #elseif os(watchOS)
            if command.hasPrefix("watch.") {
                return await WatchBridge.runWatchCommand(command)
            }
            #endif
            return ["error": "unsupported command \(command)", "code": "UNSUPPORTED_COMMAND"]
        }
    }

    // MARK: - Watch HTTPS node

    private func cancelWatchHTTP() {
        #if os(watchOS)
        watchTask?.cancel()
        watchTask = nil
        #endif
    }

    #if os(watchOS)
    @ObservationIgnored private var watchTask: Task<Void, Never>?

    private static let watchHTTP: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = OpenClawWatchHTTP.pollRequestTimeout
        config.waitsForConnectivity = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    private func openWatchHTTP(url: URL) {
        activeURL = url
        guard let base = OpenClawWatchHTTP.baseURL(gateway: url) else {
            connectTimeoutWork?.cancel(); connectTimeoutWork = nil
            shouldReconnect = false
            status = .error
            lastEvent = "Bad gateway URL: \(url.absoluteString)"
            return
        }
        let credential = deviceToken.isEmpty ? (bootstrapToken.isEmpty ? "not paired" : "setup code") : "paired"
        lastEvent = "Connecting to \(url.host ?? "gateway") over HTTPS [\(credential)]"
        let generation = connectionGeneration
        cancelWatchHTTP()
        watchTask = Task { @MainActor [weak self] in
            await self?.runWatchHTTP(base: base, gateway: url, generation: generation)
        }
    }

    private func watchFetch(_ request: URLRequest?) async throws -> (status: Int, data: Data) {
        guard let request else { throw OpenClawWatchHTTP.Failure.malformed }
        let (data, response) = try await Self.watchHTTP.data(for: request)
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
    }

    /// Challenge, signed connect, then long-poll for invokes until the session ends.
    @MainActor private func runWatchHTTP(base: URL, gateway: URL, generation: UUID) async {
        func current() -> Bool { connectionGeneration == generation && !Task.isCancelled }
        let headers = cfHeaders(for: gateway)
        let authField = activeAuthField
        let usingSetupCode = authField == "bootstrapToken"
        do {
            let challenge = try await watchFetch(OpenClawWatchHTTP.request(base, "challenge", timeout: 15, headers: headers))
            guard current() else { return }
            let nonce = try OpenClawWatchHTTP.challengeNonce(status: challenge.status, data: challenge.data).get()
            let identity = loadOrCreateIdentity()
            bootstrapping = usingSetupCode
            guard let params = OpenClawWatchHTTP.connectParams(
                deviceId: identity.deviceId,
                publicKey: base64url(identity.privateKey.publicKey.rawRepresentation),
                displayName: displayName, signedAtMs: Int64(Date().timeIntervalSince1970 * 1000),
                nonce: nonce, authField: authField, credential: activeCredential,
                sign: { payload in
                    (try? identity.privateKey.signature(for: Data(payload.utf8))).map { OpenClawSigning.base64url($0) }
                }) else {
                connectTimeoutWork?.cancel(); connectTimeoutWork = nil
                shouldReconnect = false
                status = .error
                lastEvent = "This watch isn't paired. Scan the combined setup code with the phone app."
                return
            }
            let connect = try await watchFetch(OpenClawWatchHTTP.request(base, "connect", body: params, timeout: 20, headers: headers))
            guard current() else { return }
            let session: OpenClawWatchHTTP.Session
            switch OpenClawWatchHTTP.session(status: connect.status, data: connect.data) {
            case .success(let value):
                session = value
            case .failure(.unauthorized):
                // Not worth retrying: the code is used or expired, or the gateway removed this watch.
                connectTimeoutWork?.cancel(); connectTimeoutWork = nil
                shouldReconnect = false
                status = .error
                lastEvent = usingSetupCode
                    ? "Gateway refused the setup code (used or expired). Scan a fresh code with the phone app."
                    : "Gateway refused this watch. Reset OpenClaw setup and pair again from the phone app."
                return
            case .failure(let failure):
                throw failure
            }
            connectTimeoutWork?.cancel(); connectTimeoutWork = nil
            deviceToken = session.nodeToken
            if deviceToken == session.nodeToken { bootstrapToken = "" }
            if let handoff = OpenClawOperatorGrant.handoff(auth: session.auth, gateway: voiceGatewayIdentity,
                                                          bootstrap: usingSetupCode, url: gateway),
               let data = try? JSONEncoder().encode(handoff) {
                _ = KeychainService.save(key: "ocOperatorGrant", data: data)
            }
            status = .connected
            reconnectAttempts = 0
            retryWork?.cancel(); retryWork = nil
            pendingRetries = 0
            lastEvent = grant?.allows("operator.talk") == true ? "Connected. Talk is ready." : "Connected as a watch node."
            while current() {
                let poll = try await watchFetch(OpenClawWatchHTTP.request(
                    base, "poll", bearer: session.sessionToken, timeout: OpenClawWatchHTTP.pollRequestTimeout,
                    headers: headers))
                guard current() else { return }
                switch OpenClawWatchHTTP.poll(status: poll.status, data: poll.data) {
                case .idle:
                    continue
                case .event(let name, let payload):
                    guard name == "node.invoke.request" else { continue }
                    handleInvoke(payload) { [weak self] result in
                        self?.postWatchResult(result, base: base, session: session.sessionToken, headers: headers)
                    }
                case .ended:
                    connectionLost("Watch session ended")
                    return
                case .failed(let failure):
                    throw failure
                }
            }
        } catch {
            guard current() else { return }
            connectionLost((error as? OpenClawWatchHTTP.Failure)?.message ?? error.localizedDescription)
        }
    }

    private func postWatchResult(_ result: [String: Any], base: URL, session: String, headers: [(String, String)]) {
        let request = OpenClawWatchHTTP.request(base, "result", bearer: session, body: result, timeout: 20, headers: headers)
        Task { [weak self] in _ = try? await self?.watchFetch(request) }
    }
    #endif

    // MARK: - Send

    private func send(type: String, body: [String: Any]) {
        var frame = body
        frame["type"] = type
        guard let data = try? JSONSerialization.data(withJSONObject: frame),
              let text = String(data: data, encoding: .utf8) else { return }
        ws?.sendText(text)
    }
}
