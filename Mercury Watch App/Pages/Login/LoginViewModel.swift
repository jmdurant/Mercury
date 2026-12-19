//
//  LoginViewModel.swift
//  Mercury Watch App
//
//  Created by Marco Tammaro on 02/11/24.
//

import Foundation
import SwiftUI
import TDLibKit

enum LoginViewModelState {
    case qrCodeLogin
    case tutorial
    
    case phoneNumberLogin
    case phoneNumberLoginFailure
    
    case authCode
    case authCodeFailure
    
    case twoFactorPassword
    case twoFactorPasswordFailure
}

@Observable
class LoginViewModel: TDLibViewModel {
    
    var state: LoginViewModelState? = nil {
        didSet {
            self.onStateChange(oldValue: oldValue, newValue: state)
        }
    }
    
    var isLoading: Bool = true
    var errorMessage: String? = nil {
        didSet { if let errorMessage { TelegramDiagnostics.shared.note("login error: \(errorMessage)") } }
    }
    var showFullscreenQR: Bool = false
    // Switching from a Telegram QR to phone login can require TDLib to
    // return to WaitPhoneNumber. Keep the pending number for that transition.
    private var pendingPhoneNumber: String? = nil
    private var phoneResetInFlight = false
    private var watchdog: Task<Void, Never>? = nil
    var showTermsOfService: Bool = !UserDefaults.standard.bool(forKey: "hasAcceptedTermsOfService")
    var qrCodeLink: String? = nil
    var lastInputCta: String? = nil
    /// What TDLib is doing while the QR loads, shown under the spinner so a
    /// stall says where it is (starting, waiting for network, connecting).
    var telegramStatus = "Starting Telegram…"
    private var startupObserver: NSObjectProtocol?
    /// SwiftUI can build LoginPage, and with it a LoginViewModel, more than
    /// once while the sheet is up. Each one sees WaitPhoneNumber and asked
    /// for a QR, and Telegram refuses the second with "Another authorization
    /// query has started". One request at a time; every model gets the link
    /// from the shared WaitOtherDeviceConfirmation update.
    private static var qrRequestInFlight = false
    private var qrWatchdog: Task<Void, Never>? = nil

    override init() {
        super.init()
        if let message = TDLibManager.shared.startupError { showStartupFailure(message) }
        startupObserver = NotificationCenter.default.addObserver(
            forName: TDLibManager.startupFailed, object: nil, queue: .main
        ) { [weak self] note in
            self?.showStartupFailure(note.userInfo?["message"] as? String ?? "unknown error")
        }
        armQRWatchdog()
    }

    deinit {
        if let startupObserver { NotificationCenter.default.removeObserver(startupObserver) }
        qrWatchdog?.cancel()
    }

    private func showStartupFailure(_ message: String) {
        Task { @MainActor in
            self.qrWatchdog?.cancel()
            self.isLoading = false
            self.errorMessage = "Telegram did not start: \(message)"
        }
    }

    /// The QR request has no reply when TDLib cannot reach Telegram, and the
    /// spinner covered every way out. Give up after 25 s and say how far it got.
    private func armQRWatchdog() {
        qrWatchdog?.cancel()
        qrWatchdog = Task { @MainActor in
            try? await Task.sleep(for: .seconds(25))
            guard !Task.isCancelled, self.isLoading, self.qrCodeLink == nil, self.state == nil else { return }
            self.isLoading = false
            self.errorMessage = "No QR from Telegram after 25 s. Last status: \(self.telegramStatus)"
        }
    }

    override func connectionStateUpdate(state: ConnectionState) {
        let text: String
        switch state {
        case .connectionStateWaitingForNetwork: text = "Waiting for network"
        case .connectionStateConnectingToProxy: text = "Connecting to proxy…"
        case .connectionStateConnecting: text = "Connecting to Telegram…"
        case .connectionStateUpdating: text = "Updating…"
        case .connectionStateReady: text = "Connected to Telegram"
        }
        Task { @MainActor in self.telegramStatus = text }
    }
    
    let tutorialSteps = [
        "Open Telegram on your phone",
        "Go to Settings → Devices → Link Desktop Device",
        "Point your phone at the QR code to confirm login"
    ]
    
    func onStateChange(oldValue: LoginViewModelState?, newValue: LoginViewModelState?) {
        
        self.isLoading = false
        
        switch (oldValue, newValue) {
            
        case (.phoneNumberLogin, .qrCodeLogin), // Login with phone number dismissed, request new qrcode
             (.phoneNumberLoginFailure, .qrCodeLogin), // Login with phone number failure dismissed, request new qrcode
             (.twoFactorPassword, .qrCodeLogin), // Password dismissed, request new qrcode
             (.twoFactorPasswordFailure, .qrCodeLogin): // Password failure dismissed, request new qrcode
            // After logout authorizationStateWaitPhoneNumber update will be
            // triggered and new qrcode will be requested
            self.logout()
            self.qrCodeLink = nil
            self.lastInputCta = nil
            break
        
        case (.qrCodeLogin, .twoFactorPassword): // Qrcode used, not valid anymore
            self.qrCodeLink = nil
            break
            
        case (.tutorial, .phoneNumberLogin): // Request authorization via phone number
            // Doing logout to invalide current authentication flow and start a new one
            // After logout authorizationStateWaitPhoneNumber update will be triggered
            self.logout()
            break
        
        default:
            break
        }
        
    }
    
    func didPressQR() {
        withAnimation(.bouncy) {
            showFullscreenQR.toggle()
        }
    }
    
    func didPressInfoButton() {
        self.state = .tutorial
    }
    
    func didPressLoginButton() {
        self.state = .phoneNumberLogin
    }
    
    func didPressAcceptTermsOfService() {
        showTermsOfService = false
        UserDefaults.standard.set(true, forKey: "hasAcceptedTermsOfService")
    }
    
    // MARK: - TDLib
    override func updateHandler(update: Update) {
        super.updateHandler(update: update)
        guard case .updateChatFolders(let update) = update else { return }
        Task { @MainActor in self.updateChatFolders(update) }
    }
    
    override func authorizationStateUpdate(state: AuthorizationState) {

        if case .authorizationStateWaitTdlibParameters = state {
            Task { @MainActor in self.telegramStatus = "Starting Telegram…" }
        }

        switch state {
            
        case .authorizationStateWaitPhoneNumber: // Triggered at app start and after each logout
            if self.state == .phoneNumberLogin, let pending = self.pendingPhoneNumber {
                // We reset the flow specifically to submit a phone number —
                // now that we're in the right state, submit it. (Keep
                // phoneResetInFlight set so a second "unexpected" fails loudly
                // instead of looping.)
                self.submitAuthenticationPhoneNumber(pending)
            } else if self.state != .phoneNumberLogin {
                #if os(iOS)
                // On the phone, Telegram number entry must work without a second device.
                Task { @MainActor in self.isLoading = false }
                #else
                Task { @MainActor in self.getQrcodeLink() }
                #endif
            }
            
        case .authorizationStateWaitOtherDeviceConfirmation(let info): // Requested qrcode login, link available
            Task { @MainActor in
                self.qrWatchdog?.cancel()
                withAnimation {
                    if self.qrCodeLink == nil {
                        self.state = .qrCodeLogin
                    }
                }
                self.qrCodeLink = info.link
            }
         
        case .authorizationStateWaitPassword(_):
            Task { @MainActor in
                withAnimation {
                    self.state = .twoFactorPassword
                }
            }
        
        case .authorizationStateWaitCode(_):
            Task { @MainActor in
                withAnimation {
                    self.state = .authCode
                }
            }
            
        default:
            break
        }
    }
    
    func getQrcodeLink() {
        errorMessage = nil
        isLoading = true
        if TDLibManager.shared.connectionState != .connectionStateReady {
            telegramStatus = "Requesting QR code…"
        }
        armQRWatchdog()
        if case .authorizationStateWaitOtherDeviceConfirmation(let info) = TDLibManager.shared.authorizationState {
            qrWatchdog?.cancel()
            qrCodeLink = info.link
            state = .qrCodeLogin
            return
        }
        guard !Self.qrRequestInFlight else { return }
        Self.qrRequestInFlight = true
        TelegramDiagnostics.shared.note("QR requested")
        Task {
            defer { Task { @MainActor in Self.qrRequestInFlight = false } }
            do {
                let result = try await TDLibManager.shared.client?.requestQrCodeAuthentication(otherUserIds: [])
                self.logger.log(result)
                
            } catch {
                let message = (error as? TDLibKit.Error)?.message ?? String(describing: error)
                // Another model's request is already running: its link reaches
                // this model too, so keep waiting instead of failing.
                if message.localizedCaseInsensitiveContains("another authorization query") {
                    TelegramDiagnostics.shared.note("QR request overlapped; waiting for the first")
                    return
                }
                await MainActor.run {
                    self.qrWatchdog?.cancel()
                    self.isLoading = false
                    self.errorMessage = "Could not get a Telegram QR (\(message)). Try again or use your phone number."
                }
            }
        }
    }
    
    func setPhoneNumber(_ phoneNumber: String) {
        
        // Demo
        if phoneNumber == "999" {
            LoginViewModel.logout()
            AppState.shared.isMock = true
            return
        }
        
        self.isLoading = true
        self.errorMessage = nil
        self.lastInputCta = phoneNumber
        self.pendingPhoneNumber = phoneNumber
        self.state = .phoneNumberLogin   // stops WaitPhoneNumber re-requesting a QR
        TelegramDiagnostics.shared.note("phone number submitted")

        // Watchdog: if TDLib neither returns nor delivers a follow-up state
        // (e.g. it can't reach a data center), don't spin forever.
        self.watchdog?.cancel()
        self.watchdog = Task { @MainActor in
            try? await Task.sleep(for: .seconds(25))
            if self.isLoading {
                self.isLoading = false
                self.errorMessage = "No response from Telegram — check the connection and try again."
            }
        }

        submitAuthenticationPhoneNumber(phoneNumber)
    }

    /// Calls TDLib's setAuthenticationPhoneNumber. If we're mid-QR
    /// (WaitOtherDeviceConfirmation), TDLib rejects it as "unexpected"; we
    /// reset the auth flow once (logout → WaitPhoneNumber), and the
    /// WaitPhoneNumber handler resubmits the stashed number.
    private func submitAuthenticationPhoneNumber(_ phoneNumber: String) {
        Task {
            do {
                let result = try await TDLibManager.shared.client?.setAuthenticationPhoneNumber(
                    phoneNumber: phoneNumber,
                    settings: nil
                )
                self.logger.log(result)
                await MainActor.run {
                    self.pendingPhoneNumber = nil
                    self.phoneResetInFlight = false
                }

            } catch {
                self.logger.log(error, level: .error)
                let message = (error as? TDLibKit.Error)?.message ?? String(describing: error)

                if message.localizedCaseInsensitiveContains("unexpected"), !self.phoneResetInFlight {
                    // Wrong auth state (mid-QR): reset to WaitPhoneNumber and retry once.
                    TelegramDiagnostics.shared.note("phone number refused mid-QR; resetting Telegram")
                    self.phoneResetInFlight = true
                    self.logout()
                    return
                }

                await MainActor.run {
                    self.watchdog?.cancel()
                    self.isLoading = false
                    self.pendingPhoneNumber = nil
                    self.phoneResetInFlight = false
                    self.errorMessage = message
                    if message == "PHONE_NUMBER_INVALID" {
                        self.state = .phoneNumberLoginFailure
                    }
                }
            }
        }
    }
    
    func validatePassword(_ password: String) {
        
        self.isLoading = true
        
        Task {
            do {
                let result = try await TDLibManager.shared.client?.checkAuthenticationPassword(password: password)
                self.logger.log(result)
                
                // Authenticated.. login will be dismissed by app
                
            } catch {
                self.logger.log(error, level: .error)
                guard let error = error as? TDLibKit.Error else { return }
                if error.message == "PASSWORD_HASH_INVALID" {
                    await MainActor.run {
                        self.state = .twoFactorPasswordFailure
                    }
                }
            }
        }
    }
    
    func validateAuthCode(_ code: String) {
        
        self.isLoading = true
        self.lastInputCta = code
        
        Task {
            do {
                let result = try await TDLibManager.shared.client?.checkAuthenticationCode(code: code)
                self.logger.log(result)
                
                // Authenticated (login will be dismissed by app) or password required
                
            } catch {
                self.logger.log(error, level: .error)
                guard let error = error as? TDLibKit.Error else { return }
                if error.message == "PHONE_CODE_INVALID" {
                    await MainActor.run {
                        self.state = .authCodeFailure
                    }
                }
                
            }
        }
    }
    
    @MainActor
    func updateChatFolders(_ update: UpdateChatFolders) {
        for chatFolderInfo in update.chatFolders {
            let chatList = ChatList.chatListFolder(ChatListFolder(chatFolderId: chatFolderInfo.id))
            let folder = ChatFolder(title: chatFolderInfo.name.text.text, chatList: chatList)
            AppState.shared.insertFolder(folder)
        }
    }
    
    func logout() {
        Task.detached {
            do {
                let result = try await TDLibManager.shared.client?.logOut()
                self.logger.log(result)
            } catch {
                self.logger.log(error, level: .error)
            }
        }
    }
    
    static func logout() {

        let logger = LoggerService(LoginViewModel.self)

        if AppState.shared.isMock {
            AppState.shared.isMock = false
            return
        }

        AppState.shared.clear()

        // Clear persisted user data
        UserDefaults.standard.removeObject(forKey: "hasAcceptedTermsOfService")
        KeychainService.deleteAll()

        // Clean temporary files
        try? FileManager.default.removeItem(at: FileManager.default.temporaryDirectory)

        Task.detached {
            do {
                let result = try await TDLibManager.shared.client?.logOut()
                logger.log(result)
            } catch {
                logger.log(error, level: .error)
            }

            TDLibManager.shared.close()
        }
    }
    
    static func setOnlineStatus(online: Bool = true) {
        Task {
            let logger = LoggerService(LoginViewModel.self)
            do {
                let result = try await TDLibManager.shared.client?.setOption(
                    name: "online",
                    value: .optionValueBoolean(.init(value: online))
                )
                logger.log(result)
            } catch {
                logger.log(error, level: .error)
            }
        }
    }
    
    static func setOfflineStatus() {
        setOnlineStatus(online: false)
    }
    
    // MARK: Sheets Binding
    
    var showTutorial: Binding<Bool> {
        .init(
            get: { [weak self] in
                guard let self else { return false }
                return self.state == .tutorial
            },
            set: { [weak self] in
                guard let self else { return }
                self.state = $0 ? .tutorial : .qrCodeLogin
            }
        )
    }
    
    var showPassword: Binding<Bool> {
        .init(
            get: { [weak self] in
                guard let self else { return false }
                return self.state == .twoFactorPassword || self.state == .twoFactorPasswordFailure
            },
            set: { [weak self] in
                guard let self else { return }
                if !$0 { self.state = .qrCodeLogin }
            }
        )
    }
    
    var showPhoneNumber: Binding<Bool> {
        .init(
            get: { [weak self] in
                guard let self else { return false }
                return self.state == .phoneNumberLogin || self.state == .phoneNumberLoginFailure
            },
            set: { [weak self] in
                guard let self else { return }
                if !$0 { self.state = .qrCodeLogin }
            }
       )
    }
    
    var showCode: Binding<Bool> {
        .init(
            get: { [weak self] in
                guard let self else { return false }
                return self.state == .authCode || self.state == .authCodeFailure
            },
            set: { [weak self] in
                guard let self else { return }
                if !$0 { self.state = .phoneNumberLogin }
            }
        )
    }
    
}

// MARK: - Mock
@Observable
class LoginViewModelMock: LoginViewModel {
    override init() {
        super.init()
        qrCodeLink = "Hello World"
    }
    
}
