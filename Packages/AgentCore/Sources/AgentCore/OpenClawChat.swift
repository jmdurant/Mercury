import Foundation
import Observation

/// One visible text conversation. Transports deliver callbacks on the main queue.
/// The gateway owns history. Never replay an unacknowledged send on reconnect.
@Observable
public final class OpenClawChat {
    public struct Message: Identifiable, Equatable {
        public let id = UUID()
        public let isUser: Bool
        public let text: String
    }

    public private(set) var messages: [Message] = []
    public private(set) var reply = ""
    public private(set) var ready = false
    public private(set) var waiting = false
    public private(set) var error: String?
    public private(set) var failedDraft: String?
    public private(set) var sessionKey = ""
    private var sessionID: String?
    private var runID: String?
    private var client: WebSocketTransport?
    private var deadline: DispatchWorkItem?
    private var challenged = false
    private var authenticated = false
    private var sendID: String?
    private var pendingText: String?
    private var gatewayIdentity: String?
    private var canWrite = true

    public init() {}

    public func start(agentID: String, client: WebSocketTransport, writable: Bool,
                      gateway: String? = nil,
                      parameters: @escaping (String) -> [String: Any]?,
                      connect: (WebSocketTransport) -> Void) {
        let key = OpenClawVoiceRouting.conversationKey(agentID: agentID)
        let recover = gateway != nil && gateway == gatewayIdentity && sessionKey == key
        let unsent = recover ? (pendingText ?? failedDraft) : nil
        close()
        let id = agentID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else {
            fail("Choose a valid gateway agent ID.")
            return
        }
        sessionKey = key
        gatewayIdentity = gateway
        failedDraft = unsent
        canWrite = writable
        self.client = client
        client.onClose = { [weak self, weak client] reason in
            guard let self, let client, self.client === client else { return }
            self.fail(reason ?? "Gateway disconnected. Reconnect to check history.")
        }
        client.onText = { [weak self, weak client] text in
            guard let self, let client, self.client === client,
                  let frame = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { return }
            self.receive(frame, parameters: parameters)
        }
        armTimeout()
        connect(client)
    }

    /// Backgrounding ends the text socket. An unacknowledged request may already
    /// be in gateway history, so only the user can choose to restore the text.
    public func suspend() {
        if let pendingText { failedDraft = pendingText }
        disconnect()
        messages = []
        error = nil
    }

    public func discardFailedDraft() { failedDraft = nil }

    public func close() {
        disconnect()
        gatewayIdentity = nil
        messages = []
        failedDraft = nil
        error = nil
    }

    private func disconnect() {
        deadline?.cancel()
        deadline = nil
        let old = client
        client = nil
        old?.close()
        ready = false
        waiting = false
        challenged = false
        authenticated = false
        sendID = nil
        runID = nil
        pendingText = nil
        sessionID = nil
        reply = ""
    }

    public func fail(_ message: String) {
        if let pendingText { failedDraft = pendingText }
        disconnect()
        error = message
    }

    private func armTimeout(_ seconds: Double = 25) {
        deadline?.cancel()
        let timer = DispatchWorkItem { [weak self] in
            self?.fail("Gateway timed out. Reconnect to check history before sending again.")
        }
        deadline = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: timer)
    }

    @discardableResult
    public func send(_ text: String) -> Bool {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ready, !waiting, !value.isEmpty else { return false }
        let id = UUID().uuidString
        sendID = id
        runID = id
        pendingText = value
        failedDraft = nil
        waiting = true
        reply = ""
        messages.append(Message(isUser: true, text: value))
        var params: [String: Any] = ["sessionKey": sessionKey, "message": value,
                                     "idempotencyKey": id, "deliver": false]
        if let sessionID { params["sessionId"] = sessionID }
        armTimeout(120)
        request("chat.send", id: id, params: params)
        return true
    }

    private func request(_ method: String, id: String, params: [String: Any]) {
        let frame: [String: Any] = ["type": "req", "id": id, "method": method, "params": params]
        guard let data = try? JSONSerialization.data(withJSONObject: frame) else {
            fail("Could not encode the gateway request.")
            return
        }
        client?.sendText(String(decoding: data, as: UTF8.self))
    }

    /// Reload the gateway's saved turns when returning from voice. Never
    /// interrupt an in-flight text response or overwrite a different agent.
    public func refreshAfterVoice(agentID: String) {
        guard ready, !waiting, sessionKey == OpenClawVoiceRouting.conversationKey(agentID: agentID) else { return }
        history()
    }

    private func history() {
        ready = false
        armTimeout()
        request("chat.history", id: "history", params: ["sessionKey": sessionKey, "limit": 60])
    }

    private func receive(_ frame: [String: Any], parameters: (String) -> [String: Any]?) {
        let payload = frame["payload"] as? [String: Any] ?? [:]
        if frame["type"] as? String == "event" {
            switch frame["event"] as? String {
            case "connect.challenge" where !challenged:
                guard let nonce = payload["nonce"] as? String, !nonce.isEmpty,
                      let params = parameters(nonce) else {
                    fail("Chat requires operator access. Pair again or add a gateway token.")
                    return
                }
                challenged = true
                request("connect", id: "connect", params: params)
            case "chat" where authenticated:
                handleChat(payload)
            default: break
            }
            return
        }
        guard challenged, frame["type"] as? String == "res", let id = frame["id"] as? String,
              (!authenticated && id == "connect") || (authenticated && (id == "history" || id == sendID)) else { return }
        guard frame["ok"] as? Bool == true else {
            let reason = OpenClawPairing.rejection(frame["error"] as? [String: Any] ?? [:])
            fail(reason.message)
            return
        }
        if id == "connect" {
            authenticated = true
            history()
        } else if id == "history" {
            deadline?.cancel()
            sessionID = payload["sessionId"] as? String
            messages = (payload["messages"] as? [[String: Any]] ?? []).compactMap { message in
                guard let role = message["role"] as? String, ["user", "assistant"].contains(role),
                      let text = Self.text(message) else { return nil }
                return Message(isUser: role == "user", text: text)
            }
            ready = canWrite
            if !canWrite { fail("This grant is read-only. Pair with chat access to send messages.") }
        } else if id == sendID {
            pendingText = nil
            sendID = nil
            if let issued = payload["runId"] as? String { runID = issued }
        }
    }

    private func handleChat(_ payload: [String: Any]) {
        guard waiting, let runID, payload["runId"] as? String == runID,
              let key = payload["sessionKey"] as? String,
              key == sessionKey || (sessionKey == "agentondemand-chat" && key.hasSuffix(":\(sessionKey)")) else { return }
        let message = Self.text(payload["message"] as? [String: Any] ?? [:])
        switch payload["state"] as? String {
        case "delta":
            // A matching stream already establishes receipt, even before the RPC response.
            pendingText = nil
            if let message { reply = message }
            armTimeout(120)
        case "final":
            deadline?.cancel()
            waiting = false
            pendingText = nil
            sendID = nil
            self.runID = nil
            if let text = message ?? (reply.isEmpty ? nil : reply) {
                messages.append(Message(isUser: false, text: text))
            } else {
                history()
            }
            reply = ""
        case "aborted", "error":
            pendingText = nil
            fail(payload["errorMessage"] as? String ?? "The agent stopped responding. Reconnect to check history.")
        default: break
        }
    }

    private static func text(_ message: [String: Any]) -> String? {
        let blocks = message["content"] as? [[String: Any]]
        let text = message["content"] as? String ?? message["text"] as? String
            ?? blocks?.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
                .joined(separator: "\n")
        guard let text, !text.isEmpty else { return nil }
        return text
    }
}
