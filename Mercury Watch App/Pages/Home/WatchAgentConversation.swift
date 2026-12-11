import SwiftUI

struct WatchAgentConversation: View {
    var chatId: Int64?
    var chatTitle = ""

    private let voice = LiveVoiceService.shared
    private let node = OpenClawNodeService.shared
    @State private var selection: String?

    private var selectedAgent: String {
        if let selection { return selection }
        guard let chatId else { return voice.defaultAgentId }
        let saved = voice.agentId(forChat: chatId)
        return saved.isEmpty ? node.agent(forChatTitle: chatTitle)?.id ?? "" : saved
    }

    private var agents: [OpenClawNodeService.OCAgent] {
        var byId: [String: OpenClawNodeService.OCAgent] = [:]
        for agent in voice.registeredAgents { byId[agent.id] = .init(id: agent.id, name: agent.name) }
        for agent in node.agents { byId[agent.id] = agent }
        return byId.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private var active: Bool { voice.state == .connecting || voice.state == .live }

    private var agentName: String {
        let id = active ? voice.activeAgentId : selectedAgent
        if id.isEmpty { return chatId != nil && !active ? chatTitle : "Gateway default" }
        return agents.first { $0.id == id }?.name ?? id
    }

    private var status: String {
        switch voice.state {
        case .idle: "Ready"
        case .connecting: "Connecting…"
        case .live: "Live"
        case .error: "Connection ended"
        }
    }

    var body: some View {
        List {
            Section {
                Text(agentName).font(.headline)
                Text(status).foregroundStyle(.secondary)
                Button(active ? "End" : "Talk", systemImage: active ? "phone.down.fill" : "waveform") {
                    if active { voice.stop() } else { voice.start(agentId: selectedAgent) }
                }
                .disabled(!active && selectedAgent.isEmpty && (chatId != nil || voice.backend == .custom))
                if let error = voice.lastError { Text(error).foregroundStyle(.red) }
                if let notice = voice.notice { Text(notice).foregroundStyle(.orange) }
            }

            if !voice.userTranscript.isEmpty {
                Section("You") { Text(voice.userTranscript) }
            }
            if !voice.assistantTranscript.isEmpty {
                Section("Assistant") { Text(voice.assistantTranscript) }
            }
            if !active {
                NavigationLink("Agent settings") { WatchAgentSettings() }
                let binding = Binding(get: { selectedAgent }, set: { value in
                    selection = value
                    if let chatId { voice.setAgentId(value, forChat: chatId) }
                    else { voice.defaultAgentId = value }
                })
                Section("Agent") {
                    if agents.isEmpty {
                        TextField("Agent ID", text: binding)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    } else {
                        Picker("Choose agent", selection: binding) {
                            Text(chatId == nil && voice.backend == .openClaw ? "Gateway default" : "Choose agent").tag("")
                            if !selectedAgent.isEmpty && !agents.contains(where: { $0.id == selectedAgent }) {
                                Text(selectedAgent).tag(selectedAgent)
                            }
                            ForEach(agents) { Text($0.name).tag($0.id) }
                        }
                    }
                }
            }
        }
        .navigationTitle("Live Voice")
    }
}
