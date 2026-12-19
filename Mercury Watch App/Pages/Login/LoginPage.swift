//
//  LoginPage.swift
//  Mercury Watch App
//
//  Created by Marco Tammaro on 02/11/24.
//

import SwiftUI

struct LoginPage: View {
    @State private var vm: LoginViewModel

    /// SwiftUI runs this init again whenever the parent redraws the sheet,
    /// and every LoginViewModel subscribes to TDLib and reacts to its auth
    /// state. Extra models asked Telegram for a QR behind the visible one's
    /// back: "Another authorization query has started", and on the number
    /// path a hidden model's QR request knocked TDLib out of WaitPhoneNumber
    /// so the number went nowhere. Keep one model until Telegram signs in.
    private static var current: LoginViewModel?

    init() {
        if AppState.shared.isAuthenticated == true || AppState.shared.isMock != (Self.current is LoginViewModelMock) {
            Self.current = nil
        }
        let model: LoginViewModel = Self.current ?? (AppState.shared.isMock
            ? LoginViewModelMock()
            : LoginViewModel())
        Self.current = model
        _vm = State(initialValue: model)
    }
    
    var body: some View {
        NavigationStack {
            VStack {
                if let error = vm.errorMessage, vm.qrCodeLink == nil, !vm.isLoading {
                    ScrollView {
                        Text(error).font(.caption)
                        Button("Retry", action: vm.getQrcodeLink)
                        Button("Use phone number", action: vm.didPressLoginButton)
                    }
                } else {
                    QR()
                    Text(vm.state == nil ? "Connecting..." : "Scan with Telegram")
                        .padding(.top)
                        .padding(.bottom, vm.showFullscreenQR ? 0 : -20)
                }
            }
            .containerBackground(for: .navigation) {
                background()
            }
            .navigationTitle {
                Text("Telegram")
                    .foregroundStyle(vm.showFullscreenQR ? .white : .blue)
                    .opacity(vm.showFullscreenQR ? 0 : 1)
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(
                        "Info",
                        systemImage: "info",
                        action: vm.didPressInfoButton
                    )
                    .opacity(vm.showFullscreenQR ? 0 : 1)
                }
            }
            .overlay {
                // Not .loadable: say what Telegram is doing, so a stall is readable.
                if vm.isLoading {
                    ZStack {
                        Rectangle()
                            .foregroundStyle(.thinMaterial)
                            .ignoresSafeArea(edges: .all)
                        VStack(spacing: 8) {
                            ProgressView()
                            Text(vm.telegramStatus)
                                .font(.footnote)
                                .multilineTextAlignment(.center)
                        }
                    }
                }
            }
            .sheet(isPresented: .constant(vm.showTermsOfService)) {
                AlertView.termsOfService {
                    vm.didPressAcceptTermsOfService()
                }
                .toolbar(.hidden, for: .navigationBar)
            }
            .sheet(isPresented: vm.showPassword) {
                InputCtaView(
                    model: vm.state == .twoFactorPasswordFailure ? .passwordError : .password,
                    onSubmit: vm.validatePassword
                )
                .loadable(isLoading: vm.isLoading)
            }
            .sheet(isPresented: vm.showTutorial, content: tutorialView)
            .sheet(isPresented: vm.showPhoneNumber) {
                InputCtaView(
                    model: vm.state == .phoneNumberLoginFailure ? .phoneError(vm.lastInputCta) : .phone,
                    onSubmit: vm.setPhoneNumber
                )
                .loadable(isLoading: vm.isLoading)
            }
            .sheet(isPresented: vm.showCode) {
                InputCtaView(
                    model: vm.state == .authCodeFailure ? .codeError(vm.lastInputCta) : .code,
                    onSubmit: vm.validateAuthCode
                )
                .loadable(isLoading: vm.isLoading)
            }
        }
    }
    
    @ViewBuilder
    func QR() -> some View {
        QRCodeView(text: vm.qrCodeLink) {
            ProgressView()
        }
        .aspectRatio(
            vm.showFullscreenQR ? 0.75 : 1,
            contentMode: vm.showFullscreenQR ? .fill : .fit
        )
        .ignoresSafeArea(edges: vm.showFullscreenQR ? .all : .bottom)
        .padding(.top)
        .onTapGesture(perform: vm.didPressQR)
    }
    
    @ViewBuilder
    func tutorialView() -> some View {
        ScrollView {
            StepView(steps: vm.tutorialSteps)
            TextDivider("or")
            Text("if you can’t scan the QR code login with phone number")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .padding()
            Button("Login", action: vm.didPressLoginButton)
        }
        .navigationTitle("Info")
        .scenePadding(.horizontal)
    }
    
    @ViewBuilder
    func background() -> some View {
        
        let gradient = Gradient(
            colors: [
                .bgBlue,
                .bgBlue.opacity(0.2)
            ]
        )
        
        Rectangle()
            .foregroundStyle(gradient)
    }
    
}

#Preview(traits: .mock()) {
    LoginPage()
}
