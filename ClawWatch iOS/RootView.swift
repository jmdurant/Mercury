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
    private enum Tab { case chats, talk, settings }
    @State private var selected = Tab.chats

    var body: some View {
        TabView(selection: $selected) {
            ChatListScreen()
                .tabItem { Label("Chats", systemImage: "bubble.left.and.bubble.right") }
                .tag(Tab.chats)
            LiveVoiceView(isPresented: .constant(true))
                .tabItem { Label("Talk", systemImage: "waveform") }
                .tag(Tab.talk)
            AgentSettingsScreen()
                .tabItem { Label("Settings", systemImage: "gearshape") }
                .tag(Tab.settings)
        }
        .preferredColorScheme(appearance.colorScheme)
        .onChange(of: app.pendingNotificationChatId, initial: true) { _, id in
            if id != nil { selected = .chats }
        }
        .onChange(of: phase, initial: true) { _, phase in
            guard phase == .active else { return }
            let defaults = UserDefaults(suiteName: SharedDataStore.appGroupId)
            if defaults?.data(forKey: "pendingMercuryDraft") != nil ||
                defaults?.stringArray(forKey: "pendingShares")?.isEmpty == false {
                selected = .chats
            }
        }
    }
}
