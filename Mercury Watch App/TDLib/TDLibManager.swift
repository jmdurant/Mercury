//
//  TDLibManager.swift
//  Mercury Watch App
//
//  Created by Marco Tammaro on 29/04/24.
//

import AgentCore
import Foundation
import TDLibKit
#if os(watchOS)
import WatchKit
#else
import UIKit
#endif

/// Recent Telegram startup and login steps. The watch's device.status
/// answer carries them, so a login that stalls on the wrist can be read from
/// the gateway instead of the device. Step names and error text only: never
/// phone numbers, login codes, passwords or QR links.
final class TelegramDiagnostics {
    static let shared = TelegramDiagnostics()
    private let lock = NSLock()
    private var events: [(at: Foundation.Date, text: String)] = []
    private var lastAuth = "none"
    private var lastConnection = "none"

    /// The enum case without its associated values (WaitCode carries the phone number).
    static func caseName(_ value: Any) -> String {
        String(String(describing: value).prefix { $0 != "(" })
    }

    func note(_ text: String) {
        lock.lock()
        defer { lock.unlock() }
        events.append((Foundation.Date(), text))
        if events.count > 40 { events.removeFirst(events.count - 40) }
    }

    func noteAuth(_ state: AuthorizationState) {
        let name = Self.caseName(state)
        lock.lock(); lastAuth = name; lock.unlock()
        note("auth \(name)")
    }

    func noteConnection(_ state: ConnectionState) {
        let name = Self.caseName(state)
        lock.lock(); lastConnection = name; lock.unlock()
        note("connection \(name)")
    }

    /// Only enum names and build metadata cross the gateway boundary.
    func nodeStatus() -> [String: String] {
        lock.lock()
        defer { lock.unlock() }
        return ["build": AppBuildInfo.sourceStamp, "auth": lastAuth, "connection": lastConnection]
    }

    func snapshot() -> [String: Any] {
        lock.lock()
        defer { lock.unlock() }
        let iso = ISO8601DateFormatter()
        return [
            "build": AppBuildInfo.sourceStamp,
            "auth": lastAuth,
            "connection": lastConnection,
            "recent": events.map { "\(iso.string(from: $0.at)) \($0.text)" },
            "tdlibLog": Self.tdlibLogTail(),
        ]
    }

    /// TDLib's log file, beside (not inside) its database so a logout's
    /// database wipe keeps the history of what went wrong.
    static let tdlibLogPath: String? = FileManager.default
        .urls(for: .cachesDirectory, in: .userDomainMask).first?
        .appendingPathComponent("tdlib.log").path

    private static let logKeywords = ["connect", "network", "socket", "proxy", "error", "fail",
                                      "timeout", "refused", "denied", "permitted", "dc", "auth", "ssl", "tls"]

    /// The last network and error lines of TDLib's log. Runs of 6+ digits
    /// (phone numbers, user ids, codes) are masked; lines are capped.
    static func tdlibLogTail(maxLines: Int = 40) -> [String] {
        guard let path = tdlibLogPath, let handle = FileHandle(forReadingAtPath: path) else { return [] }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: size > 131_072 ? size - 131_072 : 0)
        guard let data = try? handle.readToEnd(), let text = String(data: data, encoding: .utf8) else { return [] }
        let digits = try? NSRegularExpression(pattern: "\\d{6,}")
        let lines = text.split(separator: "\n").map(String.init).filter { line in
            let lower = line.lowercased()
            return logKeywords.contains { lower.contains($0) }
        }
        return lines.suffix(maxLines).map { line in
            var clipped = String(line.prefix(300))
            if let digits {
                clipped = digits.stringByReplacingMatches(in: clipped, range: NSRange(clipped.startIndex..., in: clipped), withTemplate: "#")
            }
            return clipped
        }
    }
}

final class TDLibManager {
    
    // Singleton
    static let shared = TDLibManager()
    private var manager: TDLibClientManager
    
    // Properties
    public var client: TDLibClient?
    public var connectionState: ConnectionState?
    public var authorizationState: AuthorizationState?
    /// Why setTdlibParameters last failed, if it did. Without it the login
    /// screen just spins, so it is shown there (see LoginViewModel).
    public private(set) var startupError: String?
    static let startupFailed = Notification.Name("TDLibManager.startupFailed")
    
    private var isClosing = false
    private let tdlibPath = FileManager.default
        .urls(for: .cachesDirectory, in: .userDomainMask)
        .first?
        .appendingPathComponent("tdlib", isDirectory: true)
        .path
    
    // Delegate
    // NSHashTable isn't thread-safe: updates arrive on TDLib's background
    // queue and enumerate the delegates while subscribe/unsubscribe mutate
    // them from other threads (view models, services). Serialize every access
    // behind a lock and always hand out an immutable snapshot to iterate.
    private var delegatesObj = NSHashTable<AnyObject>.weakObjects()
    private let delegatesLock = NSLock()
    private var delegates: [TDLibManagerProtocol] {
        delegatesLock.lock()
        defer { delegatesLock.unlock() }
        return delegatesObj.allObjects as? [TDLibManagerProtocol] ?? []
    }

    private init() {
        self.manager = TDLibClientManager()
        self.createClient()
    }

    public func subscribe(_ delegate: TDLibManagerProtocol) {
        delegatesLock.lock()
        self.delegatesObj.add(delegate)
        delegatesLock.unlock()
        if let authorizationState {
            delegate.authorizationStateUpdate(state: authorizationState)
        }
        if let connectionState {
            delegate.connectionStateUpdate(state: connectionState)
        }
    }

    public func unsubscribe(_ delegate: TDLibManagerProtocol) {
        delegatesLock.lock()
        self.delegatesObj.remove(delegate)
        delegatesLock.unlock()
    }
    
    public func close() {
        self.manager.closeClients()
    }
    
    public func createClient() {
        TelegramDiagnostics.shared.note("client created")
        self.client = self.manager.createClient(updateHandler: updateHandler)
    }
    
    private func updateHandler(data: Data, client: TDLibClient) {
        guard let update = try? client.decoder.decode(Update.self, from: data) else { return }
        
        switch update {
        case .updateMessageSendSucceeded(let event):
            Task { await TelegramUploadFiles.shared.finish(chat: event.message.chatId, temporaryID: event.oldMessageId) }
        case .updateMessageSendFailed(let event):
            Task { await TelegramUploadFiles.shared.finish(chat: event.message.chatId, temporaryID: event.oldMessageId) }
        default: break
        }
        if case .updateNewChat(let event) = update, event.chat.isSecretConversation {
            let current = event.chat.notificationSettings
            if current.useDefaultShowPreview || current.showPreview {
                let hidden = current.copyWith(showPreview: false, useDefaultShowPreview: false)
                Task {
                    try? await client.setChatNotificationSettings(chatId: event.chat.id, notificationSettings: hidden)
                }
            }
        }
        switch update {
        case .updateConnectionState(let state):
            self.updateConnectionState(state: state.state)
        case .updateAuthorizationState(let state):
            self.updateAuthorizationState(state: state.authorizationState)
        default:
            self.delegates.forEach { $0.updateHandler(update: update) }
        }
    }
    
    private func updateConnectionState(state: ConnectionState) {
        TelegramDiagnostics.shared.noteConnection(state)
        self.delegates.forEach { $0.connectionStateUpdate(state: state) }
        self.connectionState = state
    }
    
    private func updateAuthorizationState(state: AuthorizationState) {
        TelegramDiagnostics.shared.noteAuth(state)
        self.delegates.forEach { $0.authorizationStateUpdate(state: state) }
        self.authorizationState = state
        
        if state != .authorizationStateWaitTdlibParameters {
            DispatchQueue.main.async {
                let ready = state == .authorizationStateReady
                if ready, AppState.shared.isAuthenticated != true { NotificationService.requestAuthorization() }
                AppState.shared.isAuthenticated = ready
            }
        }
        
        switch state {
        case .authorizationStateWaitTdlibParameters:
            setTdlibParameters()
            break
        case .authorizationStateLoggingOut:
            Task { @MainActor in ConversationInbox.shared.clearTelegramLinks() }
            if !isClosing { self.close() }
            break
        case .authorizationStateClosing:
            self.isClosing = true
            DispatchQueue.main.async {
                AppState.shared.isAuthenticated = nil
            }
            break
        case .authorizationStateClosed:
            if let tdlibPath {
                do {
                    try FileManager.default.removeItem(atPath: tdlibPath)
                } catch {
                    LoggerService(TDLibManager.self).log(error, level: .error)
                }
            }
            TDLibManager.shared.createClient()
            DispatchQueue.main.async {
                self.isClosing = false
            }
            break
        default:
            break
        }
    }
    
    private func setTdlibParameters() {
        
        let logger = LoggerService(TDLibManager.self)
        
        Task {
            do {
                // Apply file protection to the TDLib database directory.
                // Not .complete: background sync and message receipt need
                // database access while the watch is locked
                if let tdlibPath {
                    try? FileManager.default.setAttributes(
                        [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                        ofItemAtPath: tdlibPath
                    )
                }

                let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
                #if os(watchOS)
                let device = WKInterfaceDevice.current()
                let deviceModel = device.name
                let systemVersion = "\(device.systemName) \(device.systemVersion)"
                #else
                let device = UIDevice.current
                let deviceModel = device.name
                let systemVersion = "\(device.systemName) \(device.systemVersion)"
                #endif

                #if os(iOS)
                let useMessageDatabase = true
                #else
                let useMessageDatabase = false
                #endif

                let result = try await self.client?.setTdlibParameters(
                    apiHash: SecretService.apiHash,
                    apiId: SecretService.apiId,
                    applicationVersion: appVersion,
                    databaseDirectory: tdlibPath,
                    databaseEncryptionKey: KeychainService.getOrCreateDatabaseEncryptionKey(),
                    deviceModel: deviceModel,
                    filesDirectory: nil,
                    systemLanguageCode: "en-US",
                    systemVersion: systemVersion,
                    useChatInfoDatabase: true,
                    useFileDatabase: true,
                    useMessageDatabase: useMessageDatabase,
                    useSecretChats: true,
                    useTestDc: false
                )
                
                // TDLib's own log goes to a small rotating file: it records each
                // connection attempt and why it failed, which the steps above
                // can't show. device.status returns a filtered tail of it.
                if let logPath = TelegramDiagnostics.tdlibLogPath {
                    _ = try? await self.client?.setLogStream(logStream: .logStreamFile(
                        LogStreamFile(maxFileSize: 1_000_000, path: logPath, redirectStderr: false)))
                    _ = try? await self.client?.setLogVerbosityLevel(newVerbosityLevel: 3)
                } else {
                    try await self.client?.setLogVerbosityLevel(newVerbosityLevel: 0)
                }
                
                let options = [
                    "disable_network_statistics",
                    "disable_persistent_network_statistics",
                    "use_storage_optimizer"
                ]
                
                for option in options {
                    try await self.client?.setOption(
                        name: option,
                        value: .optionValueBoolean(.init(value: true))
                    )
                }
                
                logger.log(result)
                self.startupError = nil
                TelegramDiagnostics.shared.note("parameters accepted")

            } catch {
                logger.log(error, level: .error)
                let message = (error as? TDLibKit.Error)?.message ?? String(describing: error)
                self.startupError = message
                TelegramDiagnostics.shared.note("parameters failed: \(message)")
                NotificationCenter.default.post(name: Self.startupFailed, object: nil,
                                                userInfo: ["message": message])
            }
        }
    }
    
}
