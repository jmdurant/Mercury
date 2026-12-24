import Foundation
import AgentCore

/// Cross-platform WebSocket transport backed by OkHttp on Android (via Skip Fuse
/// `AndroidPlatform`) and Network.framework `WSClient` on Apple preflight builds.
final class PlatformWebSocket: WebSocketTransport {
    var onOpen: (() -> Void)?
    var onText: ((String) -> Void)?
    var onData: ((Data) -> Void)?
    var onClose: ((String?) -> Void)?
    var onWaiting: ((String) -> Void)?

    #if os(Android)
    private let id = UUID().uuidString
    private var isOpenOrConnecting = false

    private static var registry: [String: PlatformWebSocket] = [:]
    private static var initialized = false

    private static func ensureInitialized() {
        guard !initialized else { return }
        initialized = true
        AndroidPlatform.shared.setWebSocketEventHandler { id, kind, payload in
            guard let socket = registry[id] else { return }
            switch kind {
            case "open":
                socket.onOpen?()
            case "text":
                socket.onText?(payload)
            case "binary":
                if let data = Data(base64Encoded: payload) {
                    socket.onData?(data)
                }
            case "close":
                registry.removeValue(forKey: id)
                socket.isOpenOrConnecting = false
                socket.onClose?(payload.isEmpty ? nil : payload)
            default:
                break
            }
        }
    }

    func connect(url: URL, headers: [(String, String)]) {
        guard OpenClawNetworkPolicy.validWebSocketURL(url.absoluteString) != nil else {
            onClose?("bad url")
            return
        }
        Self.ensureInitialized()
        close()
        Self.registry[id] = self
        isOpenOrConnecting = true
        var headersJSON = ""
        if !headers.isEmpty,
           let data = try? JSONSerialization.data(withJSONObject: headers.map { [$0.0, $0.1] }),
           let json = String(data: data, encoding: .utf8) {
            headersJSON = json
        }
        AndroidPlatform.shared.connectWebSocket(id: id, url: url.absoluteString, headersJSON: headersJSON)
    }

    func sendText(_ string: String) {
        guard isOpenOrConnecting else { return }
        AndroidPlatform.shared.sendWebSocketText(id: id, text: string)
    }

    func sendData(_ data: Data) {
        guard isOpenOrConnecting else { return }
        AndroidPlatform.shared.sendWebSocketBinaryBase64(id: id, base64: data.base64EncodedString())
    }

    func close() {
        isOpenOrConnecting = false
        Self.registry.removeValue(forKey: id)
        AndroidPlatform.shared.closeWebSocket(id: id)
    }
    #else
    private let client = WSClient()

    func connect(url: URL, headers: [(String, String)]) {
        client.onOpen = { [weak self] in self?.onOpen?() }
        client.onText = { [weak self] in self?.onText?($0) }
        client.onData = { [weak self] in self?.onData?($0) }
        client.onClose = { [weak self] in self?.onClose?($0) }
        client.onWaiting = { [weak self] in self?.onWaiting?($0) }
        client.connect(url: url, headers: headers)
    }

    func sendText(_ string: String) { client.sendText(string) }
    func sendData(_ data: Data) { client.sendData(data) }
    func close() { client.close() }
    #endif
}

enum PlatformSecrets {
    static func load(_ key: String) -> String {
        #if os(Android)
        return AndroidPlatform.shared.loadSecret(key)
        #else
        return UserDefaults.standard.string(forKey: "secret_\(key)") ?? ""
        #endif
    }

    static func save(_ key: String, value: String) {
        #if os(Android)
        AndroidPlatform.shared.saveSecret(key, value: value)
        #else
        if value.isEmpty {
            UserDefaults.standard.removeObject(forKey: "secret_\(key)")
        } else {
            UserDefaults.standard.set(value, forKey: "secret_\(key)")
        }
        #endif
    }

    static func delete(_ key: String) {
        #if os(Android)
        AndroidPlatform.shared.deleteSecret(key)
        #else
        UserDefaults.standard.removeObject(forKey: "secret_\(key)")
        #endif
    }
}

enum PlatformAudio {
    static func start(
        inputRate: Int,
        outputRate: Int,
        onCaptured: @escaping (String, Double) -> Void,
        onPlaybackDone: @escaping (Int) -> Void,
        onInterrupted: @escaping (String) -> Void
    ) -> String {
        #if os(Android)
        return AndroidPlatform.shared.startVoiceAudio(
            inputRate: inputRate,
            outputRate: outputRate,
            onCaptured: onCaptured,
            onPlaybackDone: onPlaybackDone,
            onInterrupted: onInterrupted
        )
        #else
        return ""
        #endif
    }

    static func playBase64(_ base64: String, sequence: Int) {
        #if os(Android)
        AndroidPlatform.shared.playVoiceBase64(base64, sequence: sequence)
        #endif
    }

    static func clearPlayback() {
        #if os(Android)
        AndroidPlatform.shared.clearVoicePlayback()
        #endif
    }

    static func setCapture(_ enabled: Bool) -> String {
        #if os(Android)
        return AndroidPlatform.shared.setVoiceCapture(enabled)
        #else
        return ""
        #endif
    }

    static func stop() {
        #if os(Android)
        AndroidPlatform.shared.stopVoiceAudio()
        #endif
    }
}

enum PlatformSensors {
    static func requestPermissions() {
        #if os(Android)
        AndroidPlatform.shared.requestPermissions()
        #endif
    }

    static func focusSummary() -> String {
        #if os(Android)
        return AndroidPlatform.shared.focusSummary()
        #else
        return "Do Not Disturb status is unavailable."
        #endif
    }

    static func altitudeSummary() -> String {
        #if os(Android)
        return AndroidPlatform.shared.altitudeSummary()
        #else
        return "Altitude unavailable."
        #endif
    }

    static func batterySummary() -> String? {
        #if os(Android)
        let s = AndroidPlatform.shared.batterySummary()
        return s.isEmpty ? nil : s
        #else
        return "Battery: 100%"
        #endif
    }

    static func deviceModel() -> String {
        #if os(Android)
        let m = AndroidPlatform.shared.deviceModel()
        return m.isEmpty ? "Android" : m
        #else
        return "Apple Preview"
        #endif
    }

    static func lastKnownLocation() -> (lat: Double, lon: Double)? {
        #if os(Android)
        let raw = AndroidPlatform.shared.lastKnownLocation()
        let parts = raw.split(separator: ",")
        guard parts.count == 2, let lat = Double(parts[0]), let lon = Double(parts[1]) else { return nil }
        return (lat, lon)
        #else
        return nil
        #endif
    }

    @discardableResult
    static func postNotification(title: String, body: String, critical: Bool) -> Bool {
        #if os(Android)
        return AndroidPlatform.shared.postNotification(title: title, body: body, critical: critical)
        #else
        return true
        #endif
    }

    static func startGatewayDiscovery(_ onFound: @escaping (String, String, Bool) -> Void) {
        #if os(Android)
        AndroidPlatform.shared.startGatewayDiscovery(onFound)
        #endif
    }

    static func stopGatewayDiscovery() {
        #if os(Android)
        AndroidPlatform.shared.stopGatewayDiscovery()
        #endif
    }

    static func scanQRCode(_ onResult: @escaping (String) -> Void) {
        #if os(Android)
        AndroidPlatform.shared.scanQRCode(onResult)
        #else
        onResult("")
        #endif
    }

    @discardableResult
    static func openExternalURL(_ url: String) -> Bool {
        #if os(Android)
        return AndroidPlatform.shared.openExternalURL(url)
        #else
        return false
        #endif
    }

    static func defaultTelegramApiId() -> Int {
        #if os(Android)
        return AndroidPlatform.shared.defaultTelegramApiId()
        #else
        return 0
        #endif
    }

    static func defaultTelegramApiHash() -> String {
        #if os(Android)
        return AndroidPlatform.shared.defaultTelegramApiHash()
        #else
        return ""
        #endif
    }

    static func isHealthConnectAvailable() -> Bool {
        #if os(Android)
        return AndroidPlatform.shared.isHealthConnectAvailable()
        #else
        return false
        #endif
    }

    static func latestHeartRateBpm() async -> Int? {
        #if os(Android)
        let bpm = await Task.detached(priority: .userInitiated) { AndroidPlatform.shared.latestHeartRateBpm() }.value
        return bpm >= 0 ? bpm : nil
        #else
        return nil
        #endif
    }

    static func todaySteps() async -> Int? {
        #if os(Android)
        let steps = await Task.detached(priority: .userInitiated) { AndroidPlatform.shared.todaySteps() }.value
        return steps >= 0 ? steps : nil
        #else
        return nil
        #endif
    }

    static func sleepSummary() async -> String? {
        #if os(Android)
        let s = await Task.detached(priority: .userInitiated) { AndroidPlatform.shared.sleepSummary() }.value
        return s.isEmpty ? nil : s
        #else
        return nil
        #endif
    }

    static func workoutSummary() async -> String? {
        #if os(Android)
        let value = await Task.detached(priority: .userInitiated) { AndroidPlatform.shared.workoutSummary() }.value
        return value.isEmpty ? nil : value
        #else
        return nil
        #endif
    }

    static func locationSummary(lookupCity: Bool) async -> String? {
        guard let fix = lastKnownLocation() else { return nil }
        #if os(Android)
        if lookupCity {
            let city: String = await withCheckedContinuation { continuation in
                AndroidPlatform.shared.lookupCity(fix.lat, fix.lon) { continuation.resume(returning: $0) }
            }
            if !city.isEmpty { return "Currently in " + city }
        }
        #endif
        return String(format: "Location: %.4f, %.4f", fix.lat, fix.lon)
    }

    static func forecast() async -> String {
        #if os(Android)
        return await withCheckedContinuation { continuation in
            AndroidPlatform.shared.forecast { continuation.resume(returning: $0) }
        }
        #else
        return ""
        #endif
    }

    static func launchSelected(_ name: String) -> Bool {
        #if os(Android)
        AndroidPlatform.shared.launchSelected(name)
        #else
        false
        #endif
    }

    static func calendarAvailability() async -> CalendarAvailability {
        #if os(Android)
        return await Task.detached(priority: .userInitiated) {
            CalendarAvailability.read(AndroidPlatform.shared.calendarSummary())
        }.value
        #else
        return .unavailable
        #endif
    }

    static func healthJsonSnapshot() async -> String {
        #if os(Android)
        return await Task.detached(priority: .userInitiated) { AndroidPlatform.shared.healthJsonSnapshot() }.value
        #else
        return "{}"
        #endif
    }
}

enum PlatformTelegram {
    static func setEventHandler(_ handler: @escaping (String, String) -> Void) {
        #if os(Android)
        AndroidPlatform.shared.setTdlibEventHandler(handler)
        #endif
    }

    static func start(apiId: Int, apiHash: String) {
        #if os(Android)
        AndroidPlatform.shared.startTdlib(apiId: apiId, apiHash: apiHash)
        #endif
    }

    static func submitPhone(_ phone: String) {
        #if os(Android)
        AndroidPlatform.shared.tdlibSubmitPhone(phone)
        #endif
    }

    static func submitCode(_ code: String) {
        #if os(Android)
        AndroidPlatform.shared.tdlibSubmitCode(code)
        #endif
    }

    static func submitPassword(_ password: String) {
        #if os(Android)
        AndroidPlatform.shared.tdlibSubmitPassword(password)
        #endif
    }

    static func logOut() {
        #if os(Android)
        AndroidPlatform.shared.tdlibLogOut()
        #endif
    }

    static func loadChats(limit: Int = 50, onResult: @escaping (String) -> Void) {
        #if os(Android)
        AndroidPlatform.shared.tdlibLoadChats(limit: limit, onResult: onResult)
        #else
        onResult("[]")
        #endif
    }

    static func loadHistory(chatId: Int64, before: Int64, limit: Int = 40, onResult: @escaping (String) -> Void) {
        #if os(Android)
        AndroidPlatform.shared.tdlibLoadHistory(chatId: chatId, before: before, limit: limit, onResult: onResult)
        #else
        onResult("[]")
        #endif
    }

    static func sendText(chatId: Int64, text: String, replyId: Int64 = 0, completed: @escaping (Bool) -> Void = { _ in }) {
        #if os(Android)
        AndroidPlatform.shared.tdlibSendText(chatId: chatId, text: text, replyId: replyId, completed: completed)
        #else
        completed(false)
        #endif
    }

    static func fetchFile(_ id: Int, result: @escaping (String) -> Void) {
        #if os(Android)
        AndroidPlatform.shared.tdlibFetchFile(id: id, result: result)
        #else
        result("")
        #endif
    }

    static func choosePhoto(_ chat: TelegramChatRow, caption: String, accepted: @escaping (String) -> Void) {
        #if os(Android)
        AndroidPlatform.shared.tdlibChoosePhoto(chat: chat.id, title: chat.identity.title, allowOnce: chat.canStartSecret, caption: caption, accepted: accepted)
        #endif
    }

    static func record(_ chat: Int64) -> String {
        #if os(Android)
        AndroidPlatform.shared.tdlibRecord(chat: chat)
        #else
        "Recording requires Android."
        #endif
    }

    static func finishRecording(send: Bool, once: Bool) {
        #if os(Android)
        AndroidPlatform.shared.tdlibFinishRecording(send: send, once: once)
        #endif
    }

    static func play(_ row: TelegramMessageRow, fileID: Int, automatic: Bool) {
        #if os(Android)
        AndroidPlatform.shared.tdlibPlay(chat: row.chatId, message: row.id, file: fileID, automatic: automatic)
        #endif
    }

    static func stopPlaying() {
        #if os(Android)
        AndroidPlatform.shared.tdlibStopPlaying()
        #endif
    }

    static func openChat(_ chatId: Int64) {
        #if os(Android)
        AndroidPlatform.shared.tdlibOpenChat(chatId)
        #endif
    }

    static func closeChat(_ chatId: Int64) {
        #if os(Android)
        AndroidPlatform.shared.tdlibCloseChat(chatId)
        #endif
    }

    static func markRead(chatId: Int64, messageId: Int64) {
        #if os(Android)
        AndroidPlatform.shared.tdlibMarkRead(chatId: chatId, messageId: messageId)
        #endif
    }
}
