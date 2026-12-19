import SwiftUI

/// The Talk tab and a chat's full-screen voice panel share one microphone.
struct LiveVoiceView: View {
    @Binding var isPresented: Bool
    var chatId: Int64? = nil
    var agentLabel: String = ""
    var suggestedAgentID: String? = nil
    var grouped = false

    private let voice = LiveVoiceService.shared
    private let node = OpenClawNodeService.shared
    @State private var agentId = ""
    @State private var selecting = false
    private var isPerChat: Bool { chatId != nil }
    private var presented: Bool { isPerChat || grouped }
    private var name: String {
        if grouped { return agentLabel }
        if let agent = pickerAgents.first(where: { $0.id == agentId }) { return agent.name }
        if !agentId.isEmpty { return agentId }
        return isPerChat || voice.backend == .custom ? "Choose an agent" : "Gateway default"
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 8) {
                if grouped {
                    Text(name).font(.headline)
                } else {
                    Button { selecting = true } label: {
                        HStack {
                            Text(name).font(.headline)
                            Image(systemName: "chevron.down").font(.caption.bold())
                        }
                    }
                    .buttonStyle(.bordered).buttonBorderShape(.capsule)
                    .disabled(voice.callActive)
                }
                if isPerChat { Text("Voice with OpenClaw").font(.caption).foregroundStyle(.secondary) }
                if agentId.isEmpty && (isPerChat || voice.backend == .custom) && !voice.callActive {
                    Spacer()
                    Button("Choose an agent to talk") { selecting = true }
                    Spacer()
                } else {
                    GeometryReader { area in
                        ScrollView {
                            AgentVoiceControls(agentID: agentId)
                                .id(agentId)
                                .frame(minHeight: area.size.height, alignment: .top)
                        }
                        .scrollBounceBehavior(.basedOnSize)
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            .background(Color.teal.opacity(0.045).ignoresSafeArea())
            .navigationTitle("Talk")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if presented {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close", systemImage: "chevron.down") { isPresented = false }
                    }
                }
            }
        }
        .sheet(isPresented: $selecting) {
            NavigationStack {
                ScrollView { agentConfig.padding() }
                    .navigationTitle("Voice agent")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { Button("Done") { selecting = false } }
            }
            .presentationDetents([.medium, .large])
        }
        .onAppear {
            if let suggestedAgentID { agentId = suggestedAgentID }
            else if let chatId { agentId = voice.agentId(forChat: chatId) }
            else { agentId = voice.defaultAgentId }
        }
    }

    // MARK: - Agent selection

    private func selectAgent(_ id: String) {
        agentId = id
        if let chatId { voice.setAgentId(id, forChat: chatId) }
        else { voice.defaultAgentId = id }
    }

    private var agentConfig: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                Text(isPerChat ? "Agent for \(agentLabel)" : "Default agent")
                    .font(.caption).foregroundStyle(.secondary)

                // Agents from the gateway roster (if available) merged with the
                // ones you've designated by labeling chats.
                if !pickerAgents.isEmpty {
                    Menu {
                        ForEach(pickerAgents) { agent in
                            Button {
                                selectAgent(agent.id)
                            } label: {
                                Label(agent.name, systemImage: agent.id == agentId ? "checkmark" : "person.circle")
                            }
                        }
                    } label: {
                        HStack {
                            Image(systemName: "person.2.wave.2")
                            Text(pickerAgents.first { $0.id == agentId }?.name
                                 ?? (agentId.isEmpty ? "Choose an agent" : agentId))
                            Spacer()
                            Image(systemName: "chevron.up.chevron.down").font(.caption2)
                        }
                        .font(.subheadline)
                    }
                    // No manual box needed when the dropdown has agents.
                } else {
                    Text("Label a chat as an agent (chat list), or enter an id below.")
                        .font(.caption2).foregroundStyle(.tertiary)
                    TextField("Agent ID", text: Binding(get: { agentId }, set: selectAgent))
                        .textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                }
                if isPerChat {
                    Button {
                        voice.defaultAgentId = agentId
                    } label: {
                        Label(
                            voice.defaultAgentId == agentId && !agentId.isEmpty
                                ? "Default agent" : "Make default agent",
                            systemImage: voice.defaultAgentId == agentId && !agentId.isEmpty
                                ? "star.fill" : "star")
                            .font(.caption)
                    }
                    .disabled(agentId.isEmpty)
                }
                Text("Change the voice service, model and connection in Settings.")
                    .font(.caption2).foregroundStyle(.tertiary)
            }
        }
    }

    /// Gateway roster (if connected) merged with agents you've registered by
    /// labeling chats. De-duplicated by id, roster names preferred.
    private var pickerAgents: [OpenClawNodeService.OCAgent] {
        var byId: [String: OpenClawNodeService.OCAgent] = [:]
        for a in voice.registeredAgents { byId[a.id] = .init(id: a.id, name: a.name) }
        for a in node.agents { byId[a.id] = a }   // roster wins on name
        return byId.values.sorted { $0.name.lowercased() < $1.name.lowercased() }
    }
}
