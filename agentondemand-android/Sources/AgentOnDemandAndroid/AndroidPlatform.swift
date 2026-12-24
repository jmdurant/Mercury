#if SKIP
import Foundation

/// Thin Skip Fuse Swift-to-Kotlin bridge for Android-only APIs:
/// OkHttp WebSockets, AudioRecord/AudioTrack 24 kHz PCM16, NsdManager,
/// Android Keystore EncryptedSharedPreferences, Battery, Location, Notifications.
public final class AndroidPlatform {
    public static let shared = AndroidPlatform()
    private init() {}

    // MARK: - WebSockets (OkHttp)

    public func setWebSocketEventHandler(_ handler: @escaping (String, String, String) -> Void) {
        AndroidWebSocketHelper.setEventCallback(handler)
    }

    public func connectWebSocket(id: String, url: String, headersJSON: String) {
        AndroidWebSocketHelper.connect(id, url, headersJSON)
    }

    public func sendWebSocketText(id: String, text: String) {
        AndroidWebSocketHelper.sendText(id, text)
    }

    public func sendWebSocketBinaryBase64(id: String, base64: String) {
        AndroidWebSocketHelper.sendBinaryBase64(id, base64)
    }

    public func closeWebSocket(id: String) {
        AndroidWebSocketHelper.close(id)
    }

    // MARK: - Voice Audio (AudioRecord + AcousticEchoCanceler + AudioTrack)

    public func startVoiceAudio(
        inputRate: Int,
        outputRate: Int,
        onCaptured: @escaping (String, Double) -> Void,
        onPlaybackDone: @escaping (Int) -> Void,
        onInterrupted: @escaping (String) -> Void
    ) -> String {
        AndroidVoiceAudioHelper.start(
            ProcessInfo.processInfo.androidContext,
            inputRate,
            outputRate,
            onCaptured,
            onPlaybackDone,
            onInterrupted
        )
    }

    public func playVoiceBase64(_ base64: String, sequence: Int) {
        AndroidVoiceAudioHelper.playBase64(base64, sequence)
    }

    public func clearVoicePlayback() {
        AndroidVoiceAudioHelper.clearPlayback()
    }

    public func setVoiceCapture(_ enabled: Bool) -> String {
        AndroidVoiceAudioHelper.setCapture(enabled)
    }

    public func stopVoiceAudio() {
        AndroidVoiceAudioHelper.stop()
    }

    // MARK: - Encrypted Secret Store

    public func loadSecret(_ key: String) -> String {
        AndroidDeviceBridge.loadSecret(ProcessInfo.processInfo.androidContext, key)
    }

    public func saveSecret(_ key: String, value: String) {
        AndroidDeviceBridge.saveSecret(ProcessInfo.processInfo.androidContext, key, value)
    }

    public func deleteSecret(_ key: String) {
        AndroidDeviceBridge.deleteSecret(ProcessInfo.processInfo.androidContext, key)
    }

    // MARK: - Sensors, Discovery & Permissions

    public func showHealthAccess() { AndroidDeviceBridge.showHealthAccess() }

    public func requestPermissions() {
        AndroidDeviceBridge.requestRuntimePermissions()
    }

    public func focusSummary() -> String {
        AndroidDeviceBridge.focusSummary(ProcessInfo.processInfo.androidContext)
    }

    public func altitudeSummary() -> String {
        AndroidDeviceBridge.altitudeSummary(ProcessInfo.processInfo.androidContext)
    }

    public func batterySummary() -> String {
        AndroidDeviceBridge.batterySummary(ProcessInfo.processInfo.androidContext)
    }

    public func isWatch() -> Bool {
        AndroidDeviceBridge.isWatch(ProcessInfo.processInfo.androidContext)
    }

    public func deviceModel() -> String {
        AndroidDeviceBridge.deviceModel()
    }

    public func lastKnownLocation() -> String {
        AndroidDeviceBridge.lastKnownLocation(ProcessInfo.processInfo.androidContext)
    }

    public func postNotification(title: String, body: String, critical: Bool) -> Bool {
        AndroidDeviceBridge.postNotification(ProcessInfo.processInfo.androidContext, title, body, critical)
    }

    public func startGatewayDiscovery(_ onFound: @escaping (String, String, Bool) -> Void) {
        AndroidDeviceBridge.startGatewayDiscovery(ProcessInfo.processInfo.androidContext, onFound)
    }

    public func stopGatewayDiscovery() {
        AndroidDeviceBridge.stopGatewayDiscovery()
    }

    // MARK: - QR Scanner, URLs & Health Connect

    public func scanQRCode(_ onResult: @escaping (String) -> Void) {
        AndroidDeviceBridge.scanQRCode(ProcessInfo.processInfo.androidContext, onResult)
    }

    public func openExternalURL(_ url: String) -> Bool {
        AndroidDeviceBridge.openExternalURL(ProcessInfo.processInfo.androidContext, url)
    }

    public func defaultTelegramApiId() -> Int {
        AndroidDeviceBridge.defaultTelegramApiId(ProcessInfo.processInfo.androidContext)
    }

    public func defaultTelegramApiHash() -> String {
        AndroidDeviceBridge.defaultTelegramApiHash(ProcessInfo.processInfo.androidContext)
    }

    public func isHealthConnectAvailable() -> Bool {
        AndroidHealthHelper.isAvailable(ProcessInfo.processInfo.androidContext)
    }

    public func latestHeartRateBpm() -> Int {
        AndroidHealthHelper.latestHeartRateBpm(ProcessInfo.processInfo.androidContext)
    }

    public func todaySteps() -> Int {
        AndroidHealthHelper.todaySteps(ProcessInfo.processInfo.androidContext)
    }

    public func sleepSummary() -> String {
        AndroidHealthHelper.sleepSummary(ProcessInfo.processInfo.androidContext)
    }

    public func workoutSummary() -> String {
        AndroidHealthHelper.workoutSummary(ProcessInfo.processInfo.androidContext)
    }

    public func lookupCity(_ lat: Double, _ lon: Double, _ result: @escaping (String) -> Void) {
        AndroidDeviceBridge.lookupCity(ProcessInfo.processInfo.androidContext, lat, lon, result)
    }

    public func forecast(_ result: @escaping (String) -> Void) {
        AndroidWeather.forecast(ProcessInfo.processInfo.androidContext, result)
    }

    public func selectLauncher(_ result: @escaping (String) -> Void) {
        AndroidDeviceBridge.selectLauncher(result)
    }

    public func launchSelected(_ name: String) -> Bool {
        AndroidDeviceBridge.launchSelected(ProcessInfo.processInfo.androidContext, name)
    }

    public func calendarSummary() -> String {
        AndroidHealthHelper.calendarSummary(ProcessInfo.processInfo.androidContext)
    }

    public func healthJsonSnapshot() -> String {
        AndroidHealthHelper.jsonSnapshot(ProcessInfo.processInfo.androidContext)
    }

    // MARK: - TDLib Telegram Client

    public func setTdlibEventHandler(_ handler: @escaping (String, String) -> Void) {
        AndroidTdlibHelper.setEventCallback(handler)
    }

    public func startTdlib(apiId: Int, apiHash: String) {
        AndroidTdlibHelper.start(ProcessInfo.processInfo.androidContext, apiId, apiHash)
    }

    public func tdlibSubmitPhone(_ phone: String) {
        AndroidTdlibHelper.submitPhone(phone)
    }

    public func tdlibSubmitCode(_ code: String) {
        AndroidTdlibHelper.submitCode(code)
    }

    public func tdlibSubmitPassword(_ password: String) {
        AndroidTdlibHelper.submitPassword(password)
    }

    public func tdlibLogOut() {
        AndroidTdlibHelper.logOut()
    }

    public func tdlibLoadChats(limit: Int, onResult: @escaping (String) -> Void) {
        AndroidTdlibHelper.loadChats(limit, onResult)
    }

    public func tdlibDeletion(chat: Int64, message: Int64, expected: Int64, action: String, callback: @escaping (String) -> Void) {
        AndroidTdlibHelper.deletion(chat, message, expected, action, callback)
    }

    public func tdlibReactions(chat: Int64, message: Int64, emoji: String, remove: Bool, callback: @escaping (String) -> Void) {
        AndroidTdlibHelper.reactions(chat, message, emoji, remove, callback)
    }

    public func tdlibSearch(chat: Int64, query: String, cursor: String, callback: @escaping (String) -> Void) {
        AndroidTdlibHelper.searchMessages(chat, query, cursor, callback)
    }

    public func tdlibLoadHistory(chatId: Int64, before: Int64, limit: Int, onResult: @escaping (String) -> Void) {
        AndroidTdlibHelper.loadHistory(chatId, before, limit, onResult)
    }

    public func tdlibTapButton(chat: Int64, message: Int64, row: Int, column: Int, key: String) {
        AndroidTdlibHelper.tapButton(chat, message, row, column, key)
    }

    public func copyMessage(_ text: String) {
        AndroidDeviceBridge.copyMessage(ProcessInfo.processInfo.androidContext, text)
    }

    public func tdlibSendText(chatId: Int64, text: String, replyId: Int64, completed: @escaping (Bool) -> Void) {
        AndroidTdlibHelper.sendText(chatId, text, replyId, completed)
    }

    public func tdlibFetchFile(id: Int, result: @escaping (String) -> Void) {
        AndroidTdlibHelper.fetchFile(id, result)
    }

    public func tdlibCreateSecret(chat: Int64) {
        AndroidTdlibHelper.createSecret(chat)
    }

    public func tdlibSetTimer(chat: Int64, seconds: Int) {
        AndroidTdlibHelper.setTimer(chat, seconds)
    }

    public func tdlibChoosePhoto(chat: Int64, title: String, allowOnce: Bool, caption: String, accepted: @escaping (String) -> Void) {
        AndroidDeviceBridge.choosePhoto(chat, title, allowOnce, caption, accepted)
    }

    public func tdlibRecord(chat: Int64) -> String {
        TelegramMedia.startRecording(ProcessInfo.processInfo.androidContext, chat)
    }

    public func tdlibFinishRecording(send: Bool, once: Bool) {
        TelegramMedia.finishRecording(send, once)
    }

    public func tdlibPlay(chat: Int64, message: Int64, file: Int, automatic: Bool) {
        TelegramMedia.play(ProcessInfo.processInfo.androidContext, chat, message, file, automatic)
    }

    public func tdlibStopPlaying() {
        TelegramMedia.stopPlaying()
    }

    public func tdlibOpenChat(_ chatId: Int64) {
        AndroidTdlibHelper.openChat(chatId)
    }

    public func tdlibCloseChat(_ chatId: Int64) {
        AndroidTdlibHelper.closeChat(chatId)
    }

    public func tdlibMarkRead(chatId: Int64, messageId: Int64) {
        AndroidTdlibHelper.markRead(chatId, messageId)
    }
}
#endif
