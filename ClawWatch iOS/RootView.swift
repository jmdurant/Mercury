//
//  RootView.swift
//  ClawWatch iOS
//

import SwiftUI

/// User-selectable app appearance. Stored via @AppStorage ("appAppearance").
enum AppAppearance: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var label: String {
        switch self {
        case .system: return "System"
        case .light:  return "Light"
        case .dark:   return "Dark"
        }
    }
    var symbol: String {
        switch self {
        case .system: return "circle.lefthalf.filled"
        case .light:  return "sun.max"
        case .dark:   return "moon"
        }
    }
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light:  return .light
        case .dark:   return .dark
        }
    }
}

struct RootView: View {
    private let app = AppState.shared
    @Environment(\.scenePhase) private var phase
    @AppStorage("appAppearance") private var appearance: AppAppearance = .system
    @State private var telegram = false

    var body: some View {
        TabView(selection: $telegram) {
            GatewayHome(openTelegram: { telegram = true })
                .tabItem { Label("OpenClaw", systemImage: "brain.head.profile") }
                .tag(false)
            Group {
                if app.isMock || app.isAuthenticated == true {
                    ChatListScreen()
                } else if telegram {
                    LoginView()
                } else {
                    Color.clear
                }
            }
            .tabItem { Label("Telegram", systemImage: "paperplane.fill") }
            .tag(true)
        }
        .preferredColorScheme(appearance.colorScheme)
        .onChange(of: app.pendingNotificationChatId, initial: true) { _, id in
            if id != nil { telegram = true }
        }
        .onChange(of: phase, initial: true) { _, phase in
            guard phase == .active else { return }
            let defaults = UserDefaults(suiteName: SharedDataStore.appGroupId)
            if defaults?.data(forKey: "pendingMercuryDraft") != nil ||
                defaults?.stringArray(forKey: "pendingShares")?.isEmpty == false {
                telegram = true
            }
        }
    }
}

private struct GatewayHome: View {
    let openTelegram: () -> Void
    private let node = OpenClawNodeService.shared
    @State private var selectedChat: OpenClawNodeService.OCAgent?
    @State private var settings = false
    @State private var voice = false

    var body: some View {
        NavigationStack {
            List {
                if node.status == .connected {
                    Section {
                        Button { voice = true } label: {
                            Label("Talk to agent", systemImage: "waveform")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets())
                    }
                    Section("Message an agent") { GatewayChats(selection: $selectedChat) }
                } else if !node.hasGateway {
                    Section {
                        VStack(spacing: 14) {
                            Image(systemName: "qrcode.viewfinder")
                                .font(.system(size: 56, weight: .light))
                                .foregroundStyle(.tint)
                            Text("Connect to OpenClaw").font(.title2.bold())
                            Text("Run `openclaw qr` on your gateway, then scan the code to connect this iPhone.")
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                            GatewayScanButton()
                                .buttonStyle(.borderedProminent)
                                .controlSize(.large)
                                .padding(.top, 6)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical)
                    }.listRowBackground(Color.clear)
                }
                if node.hasGateway {
                    Section("Gateway") { GatewayStatus() }
                }
                Section {
                    if !node.hasGateway {
                        NavigationLink { GatewaySetup(discoverOnOpen: true) } label: {
                            Label("Find on Wi-Fi", systemImage: "wifi")
                        }
                    }
                    NavigationLink { GatewaySetup() } label: {
                        Label(node.hasGateway ? "Gateway setup" : "Enter code or connect manually",
                              systemImage: "network")
                    }
                    if node.status != .connected {
                        Button { voice = true } label: { Label("Live voice", systemImage: "waveform") }
                    }
                }
                if !node.hasGateway {
                    Section("Optional") {
                        Button(action: openTelegram) {
                            Label(AppState.shared.isAuthenticated == true ? "Open Telegram" : "Connect Telegram",
                                  systemImage: "paperplane")
                        }
                    }
                }
            }
            .navigationDestination(item: $selectedChat) { agent in
                GatewayConversation(agentID: agent.id, name: agent.name)
            }
            .onChange(of: node.voiceGatewayIdentity) { _, _ in selectedChat = nil }
            .navigationTitle("AgentOnDemand")
            .toolbar {
                Button { settings = true } label: { Label("Agent settings", systemImage: "gearshape") }
            }
            .sheet(isPresented: $settings) { AgentSettingsScreen(isPresented: $settings) }
            .sheet(isPresented: $voice) { LiveVoiceView(isPresented: $voice) }
        }
    }
}
