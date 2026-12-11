import SwiftUI
import AgentCore

struct TelegramChatsTab: View {
    @State var model = AppViewModel.shared
    @State var phoneInput = ""
    @State var codeInput = ""
    @State var passwordInput = ""

    var body: some View {
        NavigationStack {
            Group {
                switch model.telegramAuthState {
                case .ready:
                    chatListView
                case .waitPhone:
                    phoneLoginView
                case .waitCode:
                    codeLoginView
                case .waitPassword:
                    passwordLoginView
                case .needsCredentials:
                    missingCredentialsView
                case .connecting, .loggingOut, .idle:
                    VStack(spacing: 16) {
                        ProgressView()
                        Text(model.telegramAuthState == .loggingOut ? "Logging out…" : "Connecting to Telegram…")
                            .foregroundStyle(.secondary)
                        if let err = model.telegramError {
                            Text(err).font(.caption).foregroundStyle(.red).multilineTextAlignment(.center)
                        }
                        Button("Retry") { model.startTelegram() }
                    }
                    .padding()
                }
            }
            .navigationTitle("Chats")
            .onAppear {
                if model.telegramAuthState == .idle {
                    model.startTelegram()
                }
            }
        }
    }

    // MARK: - Chat List

    private var pinnedRows: [TelegramChatRow] {
        model.telegramChats.filter { model.pinnedChatIds.contains($0.id) }
    }
    private var agentRows: [TelegramChatRow] {
        model.telegramChats.filter { !model.pinnedChatIds.contains($0.id) && model.assistantChatIds.contains($0.id) }
    }
    private var peopleRows: [TelegramChatRow] {
        model.telegramChats.filter { !model.pinnedChatIds.contains($0.id) && !model.assistantChatIds.contains($0.id) }
    }

    private var chatListView: some View {
        List {
            chatSection("Pinned", rows: pinnedRows)
            chatSection("Agents", rows: agentRows)
            chatSection("Chats", rows: peopleRows)
        }
        .overlay {
            if model.telegramChats.isEmpty {
                VStack(spacing: 8) {
                    if model.isLoadingChats { ProgressView() }
                    Text(model.isLoadingChats ? "Loading chats…" : "No chats yet")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .refreshable { model.refreshTelegramChats() }
        .navigationDestination(for: TelegramChatRow.self) { row in
            TelegramChatDetailView(chat: row)
        }
    }

    @ViewBuilder
    private func chatSection(_ title: String, rows: [TelegramChatRow]) -> some View {
        if !rows.isEmpty {
            Section(title) {
                ForEach(rows) { row in
                    NavigationLink(value: row) {
                        chatRowLabel(row)
                    }
                    .contextMenu {
                        Button(model.pinnedChatIds.contains(row.id) ? "Unpin" : "Pin") {
                            model.togglePinChat(row.id)
                        }
                        Button(model.assistantChatIds.contains(row.id) ? "Remove Agent Label" : "Mark as Agent") {
                            model.toggleAssistantChat(row.id)
                        }
                    }
                }
            }
        }
    }

    private func chatRowLabel(_ row: TelegramChatRow) -> some View {
        let isAgent = model.assistantChatIds.contains(row.id)
        return HStack(spacing: 12) {
            Circle()
                .fill(isAgent ? Color.cyan : Color.blue)
                .frame(width: 40, height: 40)
                .overlay(
                    Text(String(row.title.prefix(1)).uppercased())
                        .font(.headline)
                        .foregroundStyle(.white)
                )
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(row.title).font(.headline).lineLimit(1)
                    if isAgent {
                        Text("AI")
                            .font(.caption2.bold())
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.cyan.opacity(0.2))
                            .cornerRadius(4)
                    }
                }
                Text(row.subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            if row.unread > 0 {
                Text("\(row.unread)")
                    .font(.caption2.bold())
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.blue)
                    .foregroundStyle(.white)
                    .cornerRadius(10)
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: - Login Screens

    private var phoneLoginView: some View {
        Form {
            Section("Sign in to Telegram") {
                TextField("+15551234567", text: $phoneInput)
                Button("Send Code") { model.submitTelegramPhone(phoneInput) }
                    .disabled(phoneInput.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if let err = model.telegramError {
                Section { Text(err).foregroundStyle(.red).font(.caption) }
            }
        }
    }

    private var codeLoginView: some View {
        Form {
            Section("Verification Code") {
                TextField("5-digit Telegram code", text: $codeInput)
                Button("Verify Code") { model.submitTelegramCode(codeInput) }
                    .disabled(codeInput.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if let err = model.telegramError {
                Section { Text(err).foregroundStyle(.red).font(.caption) }
            }
        }
    }

    private var passwordLoginView: some View {
        Form {
            Section("Two-Step Verification Password") {
                SecureField("Telegram cloud password", text: $passwordInput)
                Button("Unlock") { model.submitTelegramPassword(passwordInput) }
                    .disabled(passwordInput.isEmpty)
            }
            if let err = model.telegramError {
                Section { Text(err).foregroundStyle(.red).font(.caption) }
            }
        }
    }

    private var missingCredentialsView: some View {
        Form {
            Section("Telegram API Credentials Required") {
                Text("Enter your Telegram API ID and API Hash from my.telegram.org (or build locally with SecretService.swift present).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("API ID", text: $model.telegramApiIdOverride)
                SecureField("API Hash", text: $model.telegramApiHashOverride)
                Button("Connect to Telegram") { model.startTelegram() }
            }
        }
    }
}

struct TelegramChatDetailView: View {
    let chat: TelegramChatRow
    @State var model = AppViewModel.shared
    @State var draft = ""

    private var isAgentChat: Bool {
        let normTitle = OpenClawVoiceRouting.normalizeName(chat.title)
        return model.assistantChatIds.contains(chat.id)
            || model.agents.contains(where: { OpenClawVoiceRouting.normalizeName($0.name) == normTitle })
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(model.activeChatMessages) { msg in
                            HStack {
                                if msg.isOutgoing { Spacer(minLength: 44) }
                                VStack(alignment: msg.isOutgoing ? .trailing : .leading, spacing: 4) {
                                    Text(msg.text)
                                        .font(.body)
                                    Text(formatTime(msg.date))
                                        .font(.caption2)
                                        .opacity(0.7)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(msg.isOutgoing ? Color.blue : Color.secondary.opacity(0.16))
                                .foregroundStyle(msg.isOutgoing ? .white : .primary)
                                .cornerRadius(14)
                                if !msg.isOutgoing { Spacer(minLength: 44) }
                            }
                            .id(msg.id)
                        }
                    }
                    .padding()
                }
                .onChange(of: model.activeChatMessages.count) { _, _ in
                    if let last = model.activeChatMessages.last?.id {
                        proxy.scrollTo(last, anchor: .bottom)
                    }
                }
            }

            HStack(spacing: 8) {
                TextField("Message", text: $draft)
                    .textFieldStyle(.roundedBorder)
                Button {
                    let text = draft
                    draft = ""
                    model.sendTelegramMessage(text, to: chat.id)
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.title2)
                }
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(10)
        }
        .navigationTitle(chat.title)
        .toolbar {
            ToolbarItem(placement: .automatic) {
                HStack(spacing: 12) {
                    if isAgentChat {
                        Button {
                            model.startLiveVoiceForChat(chat)
                        } label: {
                            Image(systemName: "waveform")
                        }
                    }
                    Button {
                        model.toggleAssistantChat(chat.id)
                    } label: {
                        Image(systemName: model.assistantChatIds.contains(chat.id) ? "sparkles" : "person")
                    }
                }
            }
        }
        .onAppear { model.openTelegramChat(chat.id) }
        .onDisappear { model.closeTelegramChat() }
    }

    private func formatTime(_ unixSeconds: Int) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(unixSeconds))
        let fmt = DateFormatter()
        fmt.timeStyle = .short
        fmt.dateStyle = .none
        return fmt.string(from: date)
    }
}
