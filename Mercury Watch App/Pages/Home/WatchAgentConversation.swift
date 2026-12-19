import SwiftUI

struct WatchAgentConversation: View {
    var chatId: Int64?
    var chatTitle = ""
    var canMatchByTitle = false

    private let voice = LiveVoiceService.shared
    private let node = OpenClawNodeService.shared
    @State private var selection: String?

    private var selectedAgent: String {
        if let selection { return selection }
        guard let chatId else { return voice.defaultAgentId }
        let saved = voice.agentId(forChat: chatId)
        return saved.isEmpty && canMatchByTitle ? node.agent(forChatTitle: chatTitle)?.id ?? "" : saved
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

    @State private var page = 0
    private var hasTranscript: Bool { !voice.assistantTranscript.isEmpty }

    var body: some View {
        // Swipe left for the reply: the crown scrolls it, and it follows along as it plays.
        TabView(selection: $page) {
            controls.tag(0)
            if hasTranscript {
                TalkTranscriptPanel(text: voice.assistantTranscript, spokenCharacters: voice.spokenCharacters)
                    .padding(.horizontal, 4)
                    .tag(1)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: hasTranscript ? .always : .never))
        .onChange(of: hasTranscript) { _, has in if !has { page = 0 } }
        .onDisappear { if voice.conversationAgentID == selectedAgent { voice.stop() } }
        .navigationTitle(agentName.isEmpty ? "Talk" : agentName)
        .navigationBarTitleDisplayMode(.inline)
    }

    private var controls: some View {
        List {
            Section {
                if active && voice.conversationAgentID == nil {
                    Button("End hands-free") { voice.stop() }.tint(.red)
                } else if selectedAgent.isEmpty && (chatId != nil || voice.backend == .custom) {
                    Text("Choose an agent below.").font(.caption)
                } else {
                    AgentVoiceControls(agentID: selectedAgent, showTranscript: { withAnimation { page = 1 } })
                        .id(selectedAgent)
                        .listRowBackground(Color.clear)
                }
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
    }
}
