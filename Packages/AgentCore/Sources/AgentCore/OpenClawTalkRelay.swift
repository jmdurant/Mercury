//
//  OpenClawTalkRelay.swift
//  AgentCore
//

import Foundation

/// OpenClaw v4 Talk relay. All methods and callbacks run on the main queue.
/// With OpenAI (GPT-Live) the Gateway owns credentials, delegation, and transcript
/// persistence. With any other realtime provider (for example `rc-voice`, the local
/// Nemotron engine) the Gateway forwards `openclaw_agent_consult` calls to this
/// client, which starts the agent run, waits for its answer and submits it back.
public final class OpenClawTalkRelay {
    public static let openAIProvider = "openai"
    public static let agentConsultTool = "openclaw_agent_consult"
    /// How long one agent consult may run before the provider is told it failed.
    public static let consultTimeout: Double = 120

    public struct AudioContract: Equatable {
        public let inputRate: Double
        public let outputRate: Double
        public let model: String

        public init(inputRate: Double, outputRate: Double, model: String) {
            self.inputRate = inputRate
            self.outputRate = outputRate
            self.model = model
        }
    }

    public struct Failure: Error {
        public let message: String
        public init(message: String) { self.message = message }
    }

    public var onReady: ((AudioContract) -> Void)?
    public var onAudio: ((Data) -> Void)?
    public var onClear: (() -> Void)?
    public var onMark: ((String) -> Void)?
    public var onTranscript: ((String, String) -> Void)?
    public var onError: ((String) -> Void)?
    public var onNotice: ((String) -> Void)?
    public var onEnded: (() -> Void)?
    public var onAuthenticated: ((String) -> Void)?
    public var onThinking: ((Bool) -> Void)?

    private struct Pending {
        let timeout: DispatchWorkItem
        let completion: (Result<[String: Any], Failure>) -> Void
    }
    private let client: WebSocketTransport
    private let connectParameters: (String) -> [String: Any]?
    private let agentId: String
    private let inConversation: Bool
    private let model: String?
    private let provider: String
    private var sessionKey: String?
    private struct Consult {
        let callId: String
        let timeout: DispatchWorkItem
    }
    /// Agent runs started for provider tool calls, by run ID.
    private var consults: [String: Consult] = [:]
    /// Tool calls being handled, so a repeated event does not start a second run.
    private var activeToolCalls: Set<String> = []
    private var toolTurns: [String: String] = [:]
    private var recentToolCalls: [String] = []
    private var pending: [String: Pending] = [:]
    private var startupTimeout: DispatchWorkItem?
    private var sessionId: String?
    private var contract: AudioContract?
    private var earlyEvents: [[String: Any]] = []
    private var earlyEventBytes = 0
    private var authenticated = false
    private var challenged = false
    private var creating = false
    private var ready = false
    private var closing = false
    private var closed = false
    private var closeRequested = false
    // Retain the connection through close acknowledgement, including a late create response.
    private var shutdownHold: OpenClawTalkRelay?
    private enum Upload {
        case audio(Data, (() -> Void)?)
        case mark(String)
    }
    private var liveInput: LocalLiveInput?
    private var supportsCancellation = false
    private var thinkingTimeout: DispatchWorkItem?
    private static let maxAudioRequests = 4
    private static let maxAudioRequestBytes = 48000
    /// About 15 s of 24 kHz PCM16 waiting to upload before giving up.
    private static let maxQueuedAudioBytes = 720_000
    private var queuedAudio: [Upload] = []
    private var queuedAudioBytes = 0
    private var audioRequests = 0
    private var markInFlight = false
    private var queuedMarks = 0
    private var inputSamples: Int64 = 0
    private var hasInput = false
    private let inputOrigin = ProcessInfo.processInfo.systemUptime * 1000
    private var outputTurn: String?
    private var retiredTurns: [String] = []

    public init(agentId: String, model: String?, provider: String = OpenClawTalkRelay.openAIProvider,
                inConversation: Bool = false, client: WebSocketTransport,
                connectParameters: @escaping (String) -> [String: Any]?) {
        self.agentId = agentId.trimmingCharacters(in: .whitespacesAndNewlines)
        self.inConversation = inConversation
        self.model = model
        let trimmedProvider = provider.trimmingCharacters(in: .whitespacesAndNewlines)
        self.provider = trimmedProvider.isEmpty ? Self.openAIProvider : trimmedProvider
        self.client = client
        self.connectParameters = connectParameters
    }

    #if canImport(Network)
    public convenience init(agentId: String, model: String?, provider: String = OpenClawTalkRelay.openAIProvider,
                            inConversation: Bool = false, connectParameters: @escaping (String) -> [String: Any]?) {
        self.init(agentId: agentId, model: model, provider: provider, inConversation: inConversation, client: WSClient(),
                  connectParameters: connectParameters)
    }
    #endif

    public func start(dial: (WebSocketTransport) -> Void) {
        guard !closing, !closed else { return }
        client.onText = { [weak self] in self?.receive($0) }
        client.onClose = { [weak self] _ in
            guard let self else { return }
            if self.closing { self.finishClose() }
            else { self.fail("OpenClaw voice disconnected. Tap Talk to reconnect.") }
        }
        client.onWaiting = { [weak self] _ in
            self?.fail("Cannot reach the OpenClaw Gateway. Check its address or remote connection.")
        }
        let timeout = DispatchWorkItem { [weak self] in
            self?.fail("OpenClaw voice did not become ready. Check Talk configuration and device approval.")
        }
        startupTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 45, execute: timeout)
        dial(client)
    }

    /// Pace saved microphone turns with gateway acknowledgements. Sending
    /// the whole recording at once would exceed the relay's in-flight limit.
    func submitRecording(_ data: Data, offset: Int = 0, completion: @escaping () -> Void) {
        guard ready, !closing, !closed else { return }
        let end = min(offset + 48000, data.count)
        appendAudio(data.subdata(in: offset..<end)) { [weak self] in
            guard let self else { return }
            if end < data.count {
                self.submitRecording(data, offset: end, completion: completion)
            } else {
                self.finishInputTurn()
                completion()
            }
        }
    }

    public func appendAudio(_ data: Data) {
        appendAudio(data, acknowledged: nil)
    }

    /// Set once on connection and whenever the user switches input modes.
    /// Recorded turns and other providers use the unmodified audio path.
    public func setLocalLive(_ enabled: Bool) {
        if liveInput != nil { thinking(false) }
        liveInput = enabled && provider == "rc-voice" ? LocalLiveInput() : nil
    }

    public func appendLiveAudio(_ data: Data) {
        guard ready, !closing, !closed else { return }
        guard let events = liveInput?.capture(data) else { appendAudio(data); return }
        for event in events {
            switch event {
            case .interrupt: interruptLocalOutput()
            case .audio(let pcm): appendAudio(pcm)
            case .finish:
                finishInputTurn()
                // A short noise burst might never produce a transcript.
                thinking(true, timeout: 8)
            }
        }
    }

    public func playbackDrained() {
        liveInput?.playbackEnded()
    }

    public func playbackResumed() {
        liveInput?.playbackStarted()
    }

    private func thinking(_ active: Bool, timeout: Double = 0) {
        thinkingTimeout?.cancel()
        thinkingTimeout = nil
        if !active { liveInput?.awaitingReply(false) }
        onThinking?(active)
        if active {
            let work = DispatchWorkItem { [weak self] in self?.thinking(false) }
            thinkingTimeout = work
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout, execute: work)
        }
    }

    private func interruptLocalOutput() {
        // Older daemons clear playback without completing the gateway's
        // cancellation handshake. Let them detect the interruption from PCM.
        guard supportsCancellation, let turn = outputTurn, let sessionId else { return }
        discardConsults(for: turn)
        retire(turn)
        outputTurn = nil
        thinking(false)
        request("talk.session.cancelOutput", ["sessionId": sessionId, "turnId": turn,
                "reason": "barge-in"], timeout: 8) { [weak self] result in
            if case .failure(let error) = result { self?.onNotice?(error.message) }
        }
        // Clearing the player can acknowledge its remaining marks. Issue
        // cancellation first, while the gateway still owns the output turn.
        onClear?()
    }

    /// Microphone buffers arrive every few tens of milliseconds. Queue them and
    /// send each request with everything queued so far, so a slow link (a watch
    /// relaying through its phone) batches audio instead of piling up requests.
    private func appendAudio(_ data: Data, acknowledged: (() -> Void)?) {
        guard ready, !closing, !closed, sessionId != nil, contract != nil, !data.isEmpty else { return }
        guard data.count.isMultiple(of: 2), queuedAudioBytes + data.count <= Self.maxQueuedAudioBytes else {
            fail("Voice upload fell behind. Check the connection and try again.")
            return
        }
        hasInput = true
        var offset = 0
        while offset < data.count {
            let end = min(offset + Self.maxAudioRequestBytes, data.count)
            queuedAudio.append(.audio(data.subdata(in: offset..<end), end == data.count ? acknowledged : nil))
            offset = end
        }
        queuedAudioBytes += data.count
        pumpAudio()
    }

    private func pumpAudio() {
        while let first = queuedAudio.first,
              ready, !closing, !closed, !markInFlight, let sessionId, let contract {
            if case .mark(let name) = first {
                // Fence both sides. Audio captured under speaker echo protection
                // must reach the gateway before it releases that protection.
                guard audioRequests == 0 else { return }
                queuedAudio.removeFirst()
                queuedMarks -= 1
                markInFlight = true
                sendMark(name, sessionId: sessionId)
                return
            }
            guard audioRequests < Self.maxAudioRequests else { return }
            var chunk = Data()
            var acks: [() -> Void] = []
            while case let .audio(data, ack)? = queuedAudio.first,
                  chunk.count + data.count <= Self.maxAudioRequestBytes {
                queuedAudio.removeFirst()
                chunk.append(data)
                if let ack { acks.append(ack); break }
            }
            queuedAudioBytes -= chunk.count
            audioRequests += 1
            let timestamp = inputOrigin + Double(inputSamples) * 1000 / contract.inputRate
            inputSamples += Int64(chunk.count / 2)
            request("talk.session.appendAudio", ["sessionId": sessionId,
                        "audioBase64": chunk.base64EncodedString(), "timestamp": timestamp], timeout: 15) { [weak self] result in
                guard let self else { return }
                self.audioRequests -= 1
                guard !self.closing else { return }
                switch result {
                case .failure(let error): self.fail(error.message)
                case .success:
                    acks.forEach { $0() }
                    self.pumpAudio()
                }
            }
        }
    }

    public func finishInputTurn() {
        guard hasInput, let contract else { return }
        appendAudio(ConversationInput.silence(sampleRate: Int(contract.inputRate)))
        hasInput = false
    }

    public func acknowledgeMark(_ name: String) {
        guard ready, !closing, let sessionId else { return }
        if provider == "rc-voice" {
            guard queuedMarks < 256 else {
                fail("Voice playback acknowledgements fell behind. Please reconnect.")
                return
            }
            queuedMarks += 1
            queuedAudio.append(.mark(name))
            pumpAudio()
            return
        }
        sendMark(name, sessionId: sessionId)
    }

    private func sendMark(_ name: String, sessionId: String) {
        liveInput?.acknowledgingPlayback()
        request("talk.session.acknowledgeMark", ["sessionId": sessionId, "markName": name]) { [weak self] result in
            guard let self, !self.closing else { return }
            if case .failure(let error) = result { self.fail(error.message); return }
            if self.markInFlight {
                self.markInFlight = false
                self.pumpAudio()
            }
        }
    }

    public func close() {
        guard !closed, !closing else { return }
        closing = true
        ready = false
        shutdownHold = self
        startupTimeout?.cancel(); startupTimeout = nil
        onReady = nil; onAudio = nil; onClear = nil; onMark = nil
        onTranscript = nil; onError = nil; onNotice = nil; onEnded = nil
        thinkingTimeout?.cancel(); thinkingTimeout = nil; onThinking = nil
        liveInput = nil
        earlyEvents.removeAll(); earlyEventBytes = 0
        queuedAudio.removeAll(); queuedAudioBytes = 0
        if sessionId != nil { closeSession() }
        else if !creating { finishClose() }
        // A create already sent still owns cleanup. Its response or deadline closes us.
    }

    private func closeSession() {
        guard !closeRequested, let sessionId else { return }
        closeRequested = true
        request("talk.session.close", ["sessionId": sessionId], timeout: 10) { [weak self] _ in
            self?.finishClose()
        }
    }

    private func finishClose() {
        closed = true
        startupTimeout?.cancel(); startupTimeout = nil
        for item in pending.values { item.timeout.cancel() }
        pending.removeAll()
        for consult in consults.values { consult.timeout.cancel() }
        consults.removeAll()
        activeToolCalls.removeAll()
        toolTurns.removeAll()
        recentToolCalls.removeAll()
        earlyEvents.removeAll()
        client.close()
        shutdownHold = nil
    }

    private func fail(_ message: String) {
        guard !closed, !closing else { return }
        let callback = onError
        close()
        callback?(message)
    }

    private func request(_ method: String, _ params: [String: Any], timeout: Double = 10,
                         completion: @escaping (Result<[String: Any], Failure>) -> Void) {
        guard !closed else { return }
        guard pending.count < 64 || method == "talk.session.close" else {
            completion(.failure(Failure(message: "The voice connection fell behind. Please reconnect.")))
            return
        }
        let id = UUID().uuidString
        let work = DispatchWorkItem { [weak self] in
            guard let self, let request = self.pending.removeValue(forKey: id) else { return }
            request.completion(.failure(Failure(message: "OpenClaw \(method) timed out.")))
        }
        let frame: [String: Any] = ["type": "req", "id": id, "method": method, "params": params]
        guard let data = try? JSONSerialization.data(withJSONObject: frame) else {
            completion(.failure(Failure(message: "Could not encode the OpenClaw voice request.")))
            return
        }
        pending[id] = Pending(timeout: work, completion: completion)
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout, execute: work)
        client.sendText(String(decoding: data, as: UTF8.self))
    }

    private func receive(_ text: String) {
        guard !closed, text.utf8.count <= 2_000_000,
              let frame = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { return }
        if frame["type"] as? String == "res", let id = frame["id"] as? String,
           let request = pending.removeValue(forKey: id) {
            request.timeout.cancel()
            if frame["ok"] as? Bool == true {
                request.completion(.success(frame["payload"] as? [String: Any] ?? [:]))
            } else {
                let error = frame["error"] as? [String: Any] ?? [:]
                let raw = OpenClawPairing.rejection(error).message
                let message = String(raw.prefix(700))
                request.completion(.failure(Failure(message: message)))
            }
            return
        }
        guard !closing, frame["type"] as? String == "event",
              let event = frame["event"] as? String,
              let payload = frame["payload"] as? [String: Any] else { return }
        if event == "connect.challenge" {
            guard !challenged, let nonce = payload["nonce"] as? String, !nonce.isEmpty else { return }
            challenged = true
            guard let params = connectParameters(nonce) else {
                fail("Pair with Talk access or add a gateway token in Gateway setup.")
                return
            }
            request("connect", params) { [weak self] result in
                guard let self, !self.closing else { return }
                switch result {
                case .failure(let error):
                    self.fail(error.message)
                case .success(let hello):
                    self.authenticated = true
                    if let auth = hello["auth"] as? [String: Any],
                       let token = auth["deviceToken"] as? String, !token.isEmpty {
                        self.onAuthenticated?(token)
                    }
                    self.createSession()
                }
            }
        } else if event == "chat", authenticated {
            handleChat(payload)
        } else if event == "talk.event", authenticated {
            if sessionId == nil, creating {
                guard earlyEvents.count < 200, earlyEventBytes + text.utf8.count <= 1_000_000 else {
                    fail("Too many voice events arrived before the session was ready.")
                    return
                }
                earlyEvents.append(payload)
                earlyEventBytes += text.utf8.count
            } else {
                handleEvent(payload)
            }
        }
    }

    private func createSession() {
        guard !closing else { return }
        if !agentId.isEmpty,
           agentId.range(of: "^[a-zA-Z0-9][a-zA-Z0-9_-]{0,63}$", options: .regularExpression) == nil {
            fail("Choose a valid OpenClaw agent ID in Agent settings.")
            return
        }
        var params: [String: Any] = ["mode": "realtime", "transport": "gateway-relay",
                                     "brain": "agent-consult", "provider": provider]
        // Only a call started inside gateway chat shares its thread. Shortcuts,
        // standalone voice and unlinked calls retain their existing history.
        if inConversation {
            sessionKey = OpenClawVoiceRouting.conversationKey(agentID: agentId)
        } else if !agentId.isEmpty {
            sessionKey = "agent:\(agentId.lowercased()):clawwatch-voice"
        }
        if let sessionKey { params["sessionKey"] = sessionKey }
        if let model { params["model"] = model }
        creating = true
        request("talk.session.create", params, timeout: 25) { [weak self] result in
            guard let self else { return }
            self.creating = false
            switch result {
            case .failure(let error):
                if self.closing { self.finishClose() }
                else { self.fail("Could not start OpenClaw Talk: \(error.message)") }
            case .success(let payload):
                guard let id = (payload["sessionId"] ?? payload["relaySessionId"]) as? String, !id.isEmpty else {
                    if self.closing { self.finishClose() }
                    else { self.fail("The Gateway returned no voice session ID. Update OpenClaw and try again.") }
                    return
                }
                self.sessionId = id
                if self.closing { self.closeSession(); return }
                let selectedModel = payload["model"] as? String ?? ""
                guard !self.clientRunsConsults || !selectedModel.isEmpty else {
                    self.fail("The Gateway returned no voice model. Check talk.realtime on the Gateway.")
                    return
                }
                guard self.clientRunsConsults || ["gpt-live-1", "gpt-live-1-codex"].contains(selectedModel) else {
                    self.fail("Choose GPT-Live API or GPT-Live ChatGPT in Voice settings. This client requires a GPT-Live model with Gateway-owned agent delegation.")
                    return
                }
                guard let audio = payload["audio"] as? [String: Any],
                      audio["inputEncoding"] as? String == "pcm16",
                      audio["outputEncoding"] as? String == "pcm16",
                      let input = audio["inputSampleRateHz"] as? Double,
                      let output = audio["outputSampleRateHz"] as? Double,
                      input == 24000, output == 24000 else {
                    self.fail("The Gateway returned an unsupported voice audio format. Expected 24 kHz PCM16.")
                    return
                }
                self.contract = AudioContract(inputRate: input, outputRate: output, model: selectedModel)
                let events = self.earlyEvents
                self.earlyEvents.removeAll(); self.earlyEventBytes = 0
                for event in events where !self.closing { self.handleEvent(event) }
            }
        }
    }

    private func handleEvent(_ payload: [String: Any]) {
        guard !closing, !closed, let sessionId,
              payload["relaySessionId"] as? String == sessionId,
              let type = payload["type"] as? String else { return }
        let turn = (payload["talkEvent"] as? [String: Any])?["turnId"] as? String
        switch type {
        case "ready":
            guard !ready, let contract else { return }
            ready = true
            startupTimeout?.cancel(); startupTimeout = nil
            onReady?(contract)
        case "audio":
            guard ready, let turn, !retiredTurns.contains(turn) else { return }
            guard let base64 = payload["audioBase64"] as? String, base64.utf8.count <= 128000,
                  let data = Data(base64Encoded: base64), !data.isEmpty, data.count.isMultiple(of: 2) else {
                fail("OpenClaw sent invalid voice audio."); return
            }
            if let current = outputTurn, current != turn { retire(current); onClear?() }
            outputTurn = turn
            liveInput?.playbackStarted()
            onAudio?(data)
        case "clear":
            guard turn == nil || turn == outputTurn else { return }
            if let current = outputTurn {
                if supportsCancellation { discardConsults(for: current) }
                retire(current)
            }
            outputTurn = nil
            liveInput?.playbackEnded()
            if liveInput != nil { thinking(false) }
            onClear?()
        case "mark":
            if ready, let name = payload["markName"] as? String {
                if provider == "rc-voice" && name.hasPrefix("rc-live-v1-") {
                    supportsCancellation = true
                    if thinkingTimeout != nil { liveInput?.awaitingReply(true) }
                }
                onMark?(name)
            }
        case "audioDone":
            if liveInput != nil, turn == nil || turn == outputTurn { thinking(false) }
        case "transcript":
            if let role = payload["role"] as? String, let text = payload["text"] as? String {
                if provider == "rc-voice", let turn, retiredTurns.contains(turn) { return }
                if liveInput != nil {
                    thinking(role == "user", timeout: Self.consultTimeout)
                    liveInput?.awaitingReply(role == "user" && supportsCancellation)
                }
                onTranscript?(role, String(text.suffix(4000)))
            }
        case "toolCall":
            guard clientRunsConsults else {
                // GPT-Live delegates on the Gateway. Never run arbitrary provider tools locally.
                fail("This Gateway requested client-owned voice tools. Select a GPT-Live model and update OpenClaw.")
                return
            }
            guard ready, let callId = payload["callId"] as? String, !callId.isEmpty,
                  !activeToolCalls.contains(callId), !recentToolCalls.contains(callId) else { return }
            if let turn, retiredTurns.contains(turn) { return }
            activeToolCalls.insert(callId)
            toolTurns[callId] = turn ?? outputTurn
            // Only the agent consult runs here; nothing else a provider asks for is executed locally.
            guard payload["name"] as? String == Self.agentConsultTool else {
                submitToolResult(callId, ["error": "This client only runs \(Self.agentConsultTool)."])
                return
            }
            runConsult(callId: callId, args: payload["args"] as? [String: Any] ?? [:])
        case "error":
            let message = String((payload["message"] as? String ?? "OpenClaw voice failed.").prefix(700))
            // Provider warnings can be recoverable; a terminal provider also sends close.
            if ready, payload["phase"] as? String == "stream" { onNotice?(message) }
            else { fail(message) }
        case "close":
            let callback = onEnded
            close()
            callback?()
        default: break
        }
    }

    /// Providers other than OpenAI leave the agent consult to the client.
    private var clientRunsConsults: Bool { provider != Self.openAIProvider }

    private func runConsult(callId: String, args: [String: Any]) {
        guard let sessionId, let sessionKey else {
            submitToolResult(callId, ["error": "Choose an OpenClaw agent in Agent settings."])
            return
        }
        guard consults.count < 8 else {
            submitToolResult(callId, ["error": "Too many agent requests are already running."])
            return
        }
        let params: [String: Any] = ["sessionKey": sessionKey, "callId": callId, "name": Self.agentConsultTool,
                                     "args": args, "relaySessionId": sessionId]
        request("talk.client.toolCall", params, timeout: 60) { [weak self] result in
            guard let self, !self.closing, !self.closed, self.activeToolCalls.contains(callId) else { return }
            switch result {
            case .failure(let error):
                self.submitToolResult(callId, ["error": error.message])
            case .success(let started):
                guard let runId = started["runId"] as? String, !runId.isEmpty else {
                    self.submitToolResult(callId, ["error": "OpenClaw did not start the agent run."])
                    return
                }
                let timeout = DispatchWorkItem { [weak self] in
                    self?.finishConsult(runId: runId, result: ["error": "The agent did not answer in time."])
                }
                self.consults[runId] = Consult(callId: callId, timeout: timeout)
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.consultTimeout, execute: timeout)
            }
        }
    }

    private func handleChat(_ payload: [String: Any]) {
        guard !closing, !closed, let runId = payload["runId"] as? String, consults[runId] != nil else { return }
        switch payload["state"] as? String {
        case "final":
            let text = Self.messageText(payload["message"])
            finishConsult(runId: runId, result: text.isEmpty ? ["error": "OpenClaw finished with no text."]
                                                             : ["result": text])
        case "error":
            let message = (payload["errorMessage"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            finishConsult(runId: runId, result: ["error": String((message ?? "The agent run failed.").prefix(700))])
        case "aborted":
            finishConsult(runId: runId, result: ["error": "The agent run was stopped."])
        default:
            break
        }
    }

    private func finishConsult(runId: String, result: [String: Any]) {
        guard let consult = consults.removeValue(forKey: runId) else { return }
        consult.timeout.cancel()
        submitToolResult(consult.callId, result)
    }

    private func discardConsults(for turn: String) {
        // The daemon has discarded this output. Ignore both a pending start
        // acknowledgement and a subsequent chat completion for that turn.
        for (runId, consult) in consults where toolTurns[consult.callId] == turn {
            consult.timeout.cancel()
            consults.removeValue(forKey: runId)
        }
        for (callId, owner) in toolTurns where owner == turn { retireToolCall(callId) }
    }

    private func retireToolCall(_ callId: String) {
        activeToolCalls.remove(callId)
        toolTurns.removeValue(forKey: callId)
        // A replay after the final chat event is still the same consult.
        recentToolCalls.append(callId)
        if recentToolCalls.count > 128 { recentToolCalls.removeFirst() }
    }

    private func submitToolResult(_ callId: String, _ result: [String: Any]) {
        retireToolCall(callId)
        guard !closing, !closed, let sessionId else { return }
        request("talk.session.submitToolResult", ["sessionId": sessionId, "callId": callId, "result": result],
                timeout: 15) { [weak self] outcome in
            guard let self, !self.closing else { return }
            if case .failure(let error) = outcome { self.onNotice?(error.message) }
        }
    }

    /// Text of an assistant chat message: a string, or its text content parts.
    static func messageText(_ message: Any?) -> String {
        if let text = message as? String { return String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(8000)) }
        guard let message = message as? [String: Any] else { return "" }
        if let text = message["text"] as? String { return messageText(text) }
        let parts = (message["content"] as? [[String: Any]] ?? []).compactMap { part -> String? in
            part["type"] as? String == "text" ? part["text"] as? String : nil
        }
        return messageText(parts.joined(separator: "\n\n"))
    }

    private func retire(_ turn: String) {
        retiredTurns.append(turn)
        if retiredTurns.count > 128 { retiredTurns.removeFirst() }
    }
}
