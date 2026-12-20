//
//  LoginPage.swift
//  Mercury Watch App
//
//  Created by Marco Tammaro on 02/11/24.
//

import SwiftUI
import AgentCore

struct SettingsPage: View {
    
    @State private var vm: SettingsViewModel
    @Bindable private var autoplay = PTTStore.shared

    init() {
        let model: SettingsViewModel = AppState.shared.isMock
            ? SettingsViewModelMock()
            : SettingsViewModel()
        _vm = State(initialValue: model)
    }
    
    var body: some View {
        ScrollView {
            avatarHeader()
            Spacer()

            Button {
                vm.loadAccountDetails()
            } label: {
                Label("Account", systemImage: "person.circle")
            }

            Button {
                vm.loadSessions()
            } label: {
                Label("Devices", systemImage: "desktopcomputer")
            }

            Picker(selection: Binding(
                get: { AutoResponderStore.doubleTapAction },
                set: { AutoResponderStore.doubleTapAction = $0 }
            )) {
                ForEach(AutoResponderStore.DoubleTapAction.allCases, id: \.self) { action in
                    Text(action.displayName).tag(action)
                }
            } label: {
                Label("Double Tap", systemImage: "hand.tap.fill")
            }

            Button {
                vm.showDndSettings = true
            } label: {
                Label("Focus Auto-Reply", systemImage: "moon.fill")
            }

            Button {
                vm.showPTTSettings = true
            } label: {
                Label("Walkie-Talkie", systemImage: "speaker.wave.2")
            }

            Button("Sign out of Telegram", role: .destructive) {
                vm.logout()
            }
            .padding(.top)

            credits()
                .padding(.top)
        }
        .sheet(isPresented: $vm.showAccountSettings) {
            accountSettingsView()
        }
        .sheet(isPresented: $vm.showDndSettings) {
            dndSettingsView()
        }
        .sheet(isPresented: $vm.showSessions) {
            sessionsView()
        }
        .sheet(isPresented: $vm.showPTTSettings) {
            pttSettingsView()
        }
    }

    @ViewBuilder
    func pttSettingsView() -> some View {
        List {
            Section {
                Toggle("Auto-play voice messages", isOn: $autoplay.isAutoPlayEnabled)
            } footer: {
                Text("Only selected chats play incoming voice messages automatically.")
            }

            Section {
                Text("\(autoplay.chatCount) \(autoplay.chatCount == 1 ? "chat" : "chats") selected")
                    .foregroundStyle(.secondary)
                Button("Remove All", role: .destructive) {
                    autoplay.clearAll()
                    vm.showPTTSettings = false
                }
            } footer: {
                Text("Open a chat and tap ••• to choose Auto-play voice messages.")
            }
        }
        .navigationTitle("Walkie-Talkie")
    }

    @ViewBuilder
    func accountSettingsView() -> some View {
        ScrollView {
            VStack(spacing: 12) {
                TextField("First Name", text: $vm.firstName)
                TextField("Last Name", text: $vm.lastName)
                TextField("Bio", text: $vm.bio)

                Button {
                    vm.saveName()
                    vm.showAccountSettings = false
                } label: {
                    if vm.isSaving {
                        ProgressView()
                    } else {
                        Label("Save", systemImage: "checkmark.circle")
                    }
                }
                .tint(.blue)
                .disabled(vm.isSaving || vm.firstName.isEmpty)
            }
        }
        .navigationTitle("Account")
    }

    @ViewBuilder
    func dndSettingsView() -> some View {
        let profiles = AutoResponderStore.getProfiles()

        List {
            Section {
                Toggle("Enable", isOn: Binding(
                    get: { AutoResponderStore.isFocusAutoReplyEnabled },
                    set: { AutoResponderStore.isFocusAutoReplyEnabled = $0 }
                ))
            } footer: {
                Text("Auto-reply when Focus/DND is active")
            }

            Section {
                Picker("Profile", selection: Binding(
                    get: { AutoResponderStore.activeProfileId },
                    set: { AutoResponderStore.activeProfileId = $0 }
                )) {
                    ForEach(profiles) { profile in
                        Text(profile.name).tag(profile.id)
                    }
                }
            } header: {
                Text("Active Profile")
            } footer: {
                Text("Auto-detects Sleep mode at night")
            }

            ForEach(profiles) { profile in
                Section(profile.name) {
                    Text(profile.message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack {
                        if profile.includeCalendar { Label("Cal", systemImage: "calendar").font(.caption2) }
                        if profile.includeWorkout { Label("Workout", systemImage: "figure.run").font(.caption2) }
                        if profile.includeHealth { Label("Health", systemImage: "heart").font(.caption2) }
                        if profile.includeLocation { Label("Loc", systemImage: "location").font(.caption2) }
                        if profile.includeBattery { Label("Bat", systemImage: "battery.50percent").font(.caption2) }
                    }
                    .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Focus Auto-Reply")
    }

    @ViewBuilder
    func sessionsView() -> some View {
        List {
            ForEach(vm.sessions) { session in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(session.name)
                            .font(.headline)
                            .lineLimit(1)
                        if session.isCurrent {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                                .font(.caption)
                        }
                    }
                    Text(session.device)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(session.lastActive)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                .swipeActions(edge: .trailing) {
                    if !session.isCurrent {
                        Button("Terminate", role: .destructive) {
                            vm.terminateSession(session)
                        }
                    }
                }
            }
        }
        .navigationTitle("Devices")
    }
    
    @ViewBuilder
    func avatarHeader() -> some View {
        ZStack {
            Image(uiImage: vm.user?.thumbnail ?? UIImage())
            .resizable()
            .frame(height: 120)
            .clipShape(Ellipse())
            .blur(radius: 30)
            .opacity(0.8)
            .liquidGlass()
            
            VStack {
                
                if let avatar = vm.user?.avatar {
                    AvatarView(model: avatar)
                        .frame(width: 50, height: 50)
                }
                
                Text(vm.user?.fullName ?? "")
                    .fontDesign(.rounded)
                    .fontWeight(.semibold)
                Text(vm.user?.mainUserName ?? "")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Text(vm.user?.phoneNumber ?? "")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(height: 120)
    }
    
    @ViewBuilder
    func credits() -> some View {
        VStack {
            TextDivider("by")
            HStack {
                creditsAvatar(
                    name: "Alessandro\nAlberti",
                    image: "alessandro"
                )
                Spacer()
                creditsAvatar(
                    name: "Marco\nTammaro",
                    image: "marco"
                )
            }
        }
        .padding(.horizontal)
    }
    
    @ViewBuilder
    func creditsAvatar(name: String, image: String) -> some View {
        VStack {
            Image(image)
                .resizable()
                .frame(width: 50, height: 50)
                .clipShape(Circle())
            Text(name)
                .multilineTextAlignment(.center)
        }
    }
}

#Preview(traits: .mock()) {
    SettingsPage()
}


struct WatchAgentSettings: View {
    private let app = AppState.shared
    @State private var login = false
    @State private var voiceAgentId = LiveVoiceService.shared.defaultAgentId
    @State private var deviceName = OpenClawNodeService.shared.displayName
    @State private var showResetConfirm = false

    var body: some View {
        List {
            Section("Telegram") {
                if app.isMock || app.isAuthenticated == true {
                    NavigationLink("Telegram account") { SettingsPage() }
                } else {
                    Button("Connect Telegram") { login = true }
                }
            }
            Section {
                ForEach(AutoResponderStore.Consent.allCases) { c in
                    Toggle(c.label, isOn: Binding(
                        get: { AutoResponderStore.isConsented(c) },
                        set: { enabled in
                            AutoResponderStore.setConsent(c, enabled)
                            if c == .health && enabled { StatusDataService.requestHealthPermissions() }
                        }
                    ))
                    .font(.caption)
                }
                NavigationLink("App actions") { DeviceActionSettings() }
                Button("Enable notifications") { NotificationService.requestAuthorization() }
                if AutoResponderStore.isConsented(.health) {
                    Button("Review Health access") { StatusDataService.requestHealthPermissions() }
                }
            } header: {
                Text("Agent may access")
            } footer: {
                Text("Applies to OpenClaw and designated Telegram chats.")
            }

            Section {
                let node = OpenClawNodeService.shared
                NavigationLink("Gateway setup") { GatewaySetup() }
                if node.hasGateway {
                    GatewayStatus()
                    Button("Re-pair voice access") { node.resetVoiceAccess() }
                }
                TextField("Device name", text: $deviceName)
                    .font(.caption2)
                    .onChange(of: deviceName) { _, v in node.displayName = v }

                Button("Reset Setup", role: .destructive) { showResetConfirm = true }
                    .font(.caption)
                    .confirmationDialog("Reset OpenClaw setup?", isPresented: $showResetConfirm, titleVisibility: .visible) {
                        Button("Reset everything", role: .destructive) {
                            node.resetSetup()
                            deviceName = node.displayName
                            voiceAgentId = ""
                        }
                        Button("Cancel", role: .cancel) {}
                    }
            } header: {
                Text("OpenClaw node")
            } footer: {
                Text("Enter a setup code or address, or find your gateway on Wi-Fi. The node reconnects when you open the app.")
            }

            Section {
                let voice = LiveVoiceService.shared
                let node = OpenClawNodeService.shared
                Text("Voice: \(voice.state.rawValue)").font(.caption)
                Picker("Voice service", selection: Binding(get: { voice.backend }, set: { voice.backend = $0 })) {
                    ForEach(LiveVoiceService.Backend.allCases) { backend in Text(backend.label).tag(backend) }
                }
                .disabled(voice.state == .live || voice.state == .connecting)
                if voice.backend == .openClaw {
                    Picker("Model", selection: Binding(get: { voice.talkModel }, set: { voice.talkModel = $0 })) {
                        ForEach(LiveVoiceService.TalkModel.allCases) { model in Text(model.label).tag(model) }
                    }
                    .disabled(voice.state == .live || voice.state == .connecting)
                    if voice.talkModel == .local {
                        Toggle("Filter Live mic", isOn: Binding(
                            get: { voice.filterLocalLive }, set: { voice.filterLocalLive = $0 }))
                            .disabled(voice.callActive)
                    }
                }
                if let error = voice.lastError {
                    Text(error).font(.caption2).foregroundStyle(.red)
                }
                if let notice = voice.notice {
                    Text(notice).font(.caption2).foregroundStyle(.orange)
                }

                // Agent picker — fed by the gateway roster (node connected)
                if !node.agents.isEmpty {
                    Picker("Agent", selection: $voiceAgentId) {
                        ForEach(node.agents) { agent in
                            Text(agent.name).tag(agent.id)
                        }
                    }
                    .font(.caption)
                    .onChange(of: voiceAgentId) { _, id in voice.defaultAgentId = id }
                } else if !voice.defaultAgentId.isEmpty {
                    Text("Agent: \(voice.defaultAgentId)").font(.caption2).foregroundStyle(.secondary)
                }

                Button(voice.state == .live || voice.state == .connecting ? "End" : "Talk to Agent") {
                    if voice.state == .live || voice.state == .connecting { voice.stop() }
                    else { voice.start(agentId: voiceAgentId.isEmpty ? nil : voiceAgentId) }
                }
                .font(.caption)
                if !voice.assistantTranscript.isEmpty {
                    Text(voice.assistantTranscript).font(.caption2).lineLimit(8)
                }
            } header: {
                Text("Live voice")
            } footer: {
                Text("Voice settings sync with iPhone. OpenClaw Talk uses the Gateway connection; Custom uses your saved voice server. Keep the app open while connecting.")
            }

            Section("About") {
                Text(AppBuildInfo.line()).font(.caption2).foregroundStyle(.secondary)
            }

            Section("Recent agent activity") {
                let log = AutoResponderStore.auditLog()
                if log.isEmpty {
                    Text("No activity yet").font(.caption2).foregroundStyle(.secondary)
                } else {
                    ForEach(log.prefix(20), id: \.self) { entry in
                        Text(entry).font(.system(.caption2, design: .monospaced))
                    }
                    Button("Clear Log", role: .destructive) {
                        AutoResponderStore.clearAudit()
                    }
                }
            }
        }
        .navigationTitle("Settings")
        .sheet(isPresented: $login) { LoginPage() }
        .onChange(of: app.isAuthenticated) { _, ready in if ready == true { login = false } }
    }
}
