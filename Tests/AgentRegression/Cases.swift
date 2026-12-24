import CryptoKit
import Foundation

@main
struct AgentRegression {
    @MainActor static func main() async {
        // The runner gives this process a unique executable name. Its defaults
        // domain is separate from the app and is removed when the test finishes.
        defer { UserDefaults.standard.removePersistentDomain(forName: ProcessInfo.processInfo.processName) }
        await testConsent()
        testGatewayReplacement()
        testCombinedWatchSetup()
        testGatewayHandoff()
        await testNode()
        testVoice()
        testTalk()
        testTalkVoiceLifecycle()
        print("PASS: consent, watch relay, node results/reconnection, voice lifecycle")
    }

    @MainActor static func testConsent() async {
        UserDefaults.standard.removeObject(forKey: "agentConsent")
        check(!AutoResponderStore.isConsented(.health), "Health requires opt-in")
        AutoResponderStore.setConsent(.calendar, false)
        check(!AutoResponderStore.isConsented(.health), "Another toggle cannot grant Health")
        AutoResponderStore.setConsent(.health, true)
        check(AutoResponderStore.isConsented(.health), "Health opt-in should persist")
        consent(false)
        for command in ["#hr", "#heart", "#heartrate", "#workout", "#activity", "#oxygen", "#breathing", "#dist", "#noise", "#status", "#full", "#dump"] {
            check(AutoResponderStore.consentDenial(for: command) != nil, "Denied command escaped: \(command)")
        }
        AutoResponderStore.setConsent(.calendar, true)
        check(AutoResponderStore.consentDenial(for: "#cal") == nil, "Calendar must remain available")
        check(AutoResponderStore.consentDenial(for: "#call Alice") != nil, "Calendar cannot authorize a call")
        AutoResponderStore.setConsent(.actions, true)
        AutoResponderStore.setConsent(.calendar, false)
        check(AutoResponderStore.consentDenial(for: "#CALL Alice") == nil, "Calls use Actions, not Calendar")
        check(AutoResponderStore.consentDenial(for: "#remind meeting") != nil, "Reminder requires Calendar too")
        AutoResponderStore.setConsent(.health, true)
        check(AutoResponderStore.consentDenial(for: "#json") != nil, "JSON snapshot also exposes location")
        check(AutoResponderStore.consentDenial(for: "health.snapshot") != nil, "Node snapshot also exposes location")

        consent(false)
        let responder = ResponderHarness()
        for text in ["heart rate", "where are you", "calendar", "music", "workout", "weather", "full status", "everything", "driving", "sleep", "altitude", "distance", "reminder", "breathing"] {
            let reply = await responder.query(text)
            check(reply?.contains("disabled") == true, "Natural language must report denial: \(text)")
            check(StatusDataService.calls.isEmpty, "Denied query touched sensors: \(text)")
        }
        let mixed = await responder.query("heart rate and battery")
        check(mixed?.contains("disabled") == true, "Mixed query should report denied health")
        check(StatusDataService.calls == ["buildBatteryStatus"], "Mixed query should fetch only permitted battery")

        consent(false)
        for command in ["watch.heart", "watch.temp", "watch.o2", "watch.rings", "watch.health"] {
            let result = await WatchBridge.runWatchCommand(command)
            check(result["code"] as? String == "PERMISSION_DENIED", "Watch must enforce its own consent")
        }
        check(StatusDataService.calls.isEmpty, "Denied watch relay touched sensors")
        consent(true)
        _ = await responder.query("heart rate and battery")
        check(StatusDataService.calls.contains("getCurrentHeartRate"), "Allowed health query should still work")
        let result = await WatchBridge.runWatchCommand("watch.heart")
        check(result["bpm"] as? Int == 72, "Allowed watch relay should work")

        // Security hardening checks: URL allowlist, NL default off, deduplicated NL matching, Keychain migration
        check(!AutoResponderStore.isNaturalLanguageEnabled, "Natural-language auto-replies must default to off")
        check(AutoResponderStore.allowedOpenURL("https://example.com/path") != nil, "HTTPS URL must be allowed")
        check(AutoResponderStore.allowedOpenURL("http://example.com") != nil, "HTTP URL must be allowed")
        for blocked in ["tel:5551234", "facetime://alice", "sms:5551234", "file:///etc/passwd", "javascript:alert(1)", "https://"] {
            check(AutoResponderStore.allowedOpenURL(blocked) == nil, "Unsafe URL must be rejected: \(blocked)")
        }
        StatusDataService.calls = []
        _ = await responder.query("how did you sleep")
        check(StatusDataService.calls == ["buildSleepStatus"], "Sleep query must not fire duplicate sleep lookups")
        StatusDataService.calls = []
        _ = await responder.query("what is the temperature outside")
        check(StatusDataService.calls == ["buildWeatherStatus"], "Weather temperature query must not also read wrist temp")

        // Legacy plaintext token migration into Keychain + scrubbing
        KeychainService.values.removeValue(forKey: "agentToken")
        UserDefaults.standard.set("LEGACY_CMD_TOKEN", forKey: "agentToken")
        check(AutoResponderStore.token == "LEGACY_CMD_TOKEN", "Legacy command token should migrate")
        check(UserDefaults.standard.string(forKey: "agentToken") == nil, "Legacy plaintext command token must be scrubbed")
        check(KeychainService.loadString(forKey: "agentToken") == "LEGACY_CMD_TOKEN", "Migrated command token must live in Keychain")
        AutoResponderStore.token = nil
        check(KeychainService.loadString(forKey: "agentToken") == nil, "Clearing token must remove it from Keychain")
    }

    @MainActor static func testGatewayReplacement() {
        let node = OpenClawNodeService()
        node.resetSetup()
        defer { node.resetSetup() }
        node.remoteURL = "wss://first.test"
        node.isAutoConnect = true
        node.resumeIfEnabled()
        let old = WSClient.instances.last!
        node.resumeIfEnabled()
        check(WSClient.instances.last === old, "Duplicate active events must share a connection")
        hello(old)
        node.deviceToken = "old"
        node.token = "old-master"
        check(!node.applyPairing(url: "ws://public.test", bootstrapToken: "bad"), "Reject public cleartext")
        check(!node.applySetupCode("invalid") && !old.closed, "Invalid input must preserve the connection")
        let code = Data(#"{"url":"wss://next.test","bootstrapToken":"fresh"}"#.utf8).base64EncodedString()
        check(node.applySetupCode(code), "Valid setup code should connect")
        let next = WSClient.instances.last!
        check(next !== old && old.closed, "Pairing must replace an active connection")
        check(node.deviceToken.isEmpty && node.token.isEmpty && node.remoteURL.isEmpty, "Old credentials and route must not follow")
        check(node.bootstrapToken == "fresh" && node.gatewayURL == "wss://next.test", "Use new bootstrap")
        hello(old)
        check(node.status == .connecting, "Late frames from the old gateway must be ignored")
        node.stop(disableAutoConnect: false)
        node.resumeIfEnabled()
        check(WSClient.instances.last !== next, "Resume after background")
        node.stop()
        node.resumeIfEnabled()
        check(node.status == .idle, "Explicit disconnect must survive foregrounding")
        check(!node.configureGateway(primary: "", remote: "ws://public.test", gatewayToken: "",
                                     clientID: "", clientSecret: ""), "Require TLS for tunnel")
        check(node.configureGateway(primary: "ws://192.168.1.2", remote: "wss://next.test",
                                    gatewayToken: "new", clientID: "id", clientSecret: "secret"), "Manual setup")
        check(node.connectedViaRemote && node.token == "new", "Use tunnel when LAN discovery fails")
        node.deviceToken = "approved"
        check(node.configureGateway(primary: node.gatewayURL, remote: node.remoteURL,
                                    gatewayToken: "talk", clientID: "id", clientSecret: "secret"), "Add Talk access")
        check(node.deviceToken == "approved", "Adding a Talk token must keep node approval")
        check(node.applyPairing(url: "wss://next.test", bootstrapToken: "replacement"), "Pair via saved tunnel")
        check(node.gatewayURL == "ws://192.168.1.2", "Pairing through a known tunnel must retain LAN access")
        TestKeyValueStore.default.set("wss://another-device.test", forKey: "ocGatewayURL")
        check(node.gatewayURL == "ws://192.168.1.2", "iCloud must not redirect a configured Watch")
        KeychainService.saveString(#"{"gateway":"wss://another-device.test|","secret":"other"}"#,
                                   forKey: "ocGatewayToken", synchronizable: true)
        check(node.token == "talk", "A different phone gateway must not remove the Watch's local credential")
        node.gatewayURL = "wss://other.test"
        check(node.token.isEmpty && node.bootstrapToken.isEmpty, "Prior secrets must not follow a changed route")
        print("PASS: standalone setup, pairing replacement, cold launch and resume")
    }

    @MainActor static func testCombinedWatchSetup() {
        let node = OpenClawNodeService()
        let bridge = WatchBridge.shared
        node.resetSetup()
        bridge.pairingRequests = []
        defer {
            node.resetSetup()
            bridge.pairingRequests = []
            bridge.pairingReachable = true
        }
        let combined = Data(#"{"url":"wss://combined.test","bootstrapToken":"phone-token","watchBootstrapToken":"watch-token"}"#.utf8).base64EncodedString()
        check(node.applySetupCode(combined), "Combined setup should pair the phone")
        check(node.bootstrapToken == "phone-token", "Phone must retain its own token")
        check(bridge.pairingRequests.count == 1 &&
              bridge.pairingRequests[0].url == "wss://combined.test" &&
              bridge.pairingRequests[0].token == "watch-token", "Forward only the dedicated Watch token")
        let phoneOnly = Data(#"{"url":"wss://phone.test","bootstrapToken":"phone-only"}"#.utf8).base64EncodedString()
        check(node.applySetupCode(phoneOnly), "Phone-only setup remains supported")
        check(bridge.pairingRequests.count == 1, "Phone-only setup must not forward its token")
        check(!node.applySetupCode("invalid") && bridge.pairingRequests.count == 1,
              "Invalid setup must not reach the Watch")
        bridge.pairingReachable = false
        check(node.applySetupCode(combined) && node.bootstrapToken == "phone-token",
              "An unreachable Watch must not fail phone pairing")
        print("PASS: combined setup sends the Watch its own token and preserves phone-only pairing")
    }

    @MainActor static func testGatewayHandoff() {
        let node = OpenClawNodeService()
        node.resetSetup()
        defer { node.resetSetup() }
        check(node.applyPairing(url: "wss://watch.test", bootstrapToken: "setup"), "Standalone pairing")
        let first = WSClient.instances.last!
        let challenge: [String: Any] = ["type": "event", "event": "connect.challenge", "payload": ["nonce": "test"]]
        first.frame(challenge)
        let nodeParams = first.sent.last!["params"] as! [String: Any]
        let clientMetadata = nodeParams["client"] as! [String: Any]
        check(clientMetadata["id"] as? String == "openclaw-ios" &&
              clientMetadata["deviceFamily"] as? String == "iPhone" &&
              clientMetadata["platform"] as? String == "ios", "Use mobile pairing metadata for an iPhone")
        let device = nodeParams["device"] as! [String: Any]
        func unbase64(_ value: String) -> Data {
            var b64 = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            while !b64.count.isMultiple(of: 4) { b64 += "=" }
            return Data(base64Encoded: b64)!
        }
        let proof = ["v3", device["id"] as! String, "openclaw-ios", "node", "node", "",
                     String(device["signedAt"] as! Int64), "setup", "test", "ios", "iphone"].joined(separator: "|")
        let key = try! Curve25519.Signing.PublicKey(rawRepresentation: unbase64(device["publicKey"] as! String))
        check(key.isValidSignature(unbase64(device["signature"] as! String), for: Data(proof.utf8)),
              "Pairing signature must cover normalized metadata")
        print("PASS: iPhone mobile pairing metadata and normalized signature")
        check((nodeParams["auth"] as? [String: String])?["bootstrapToken"] == "setup", "Use setup grant")
        first.frame(["type": "res", "id": "connect", "ok": true, "payload": [
            "auth": ["deviceToken": "node-only", "role": "node",
                     "deviceTokens": [["role": "operator", "deviceToken": "chat-access",
                                       "scopes": ["operator.read", "operator.write"]]]]
        ]])
        check(node.deviceToken == "node-only" && node.bootstrapToken.isEmpty, "Keep node role separate")
        check(node.voiceCredential()?.value == "chat-access", "Use scoped operator handoff for Talk")
        let roster = WSClient.instances.last!
        check(roster !== first, "Request roster after device approval")
        roster.frame(challenge)
        let read = roster.sent.last!["params"] as! [String: Any]
        check((read["auth"] as? [String: String])?["deviceToken"] == "chat-access", "Read with operator grant")
        hello(roster)
        roster.frame(["type": "res", "id": "agents.list", "ok": true, "payload": [
            "defaultId": "test", "agents": [["id": "test", "name": "Test Agent"]]
        ]])
        check(node.agents.first?.name == "Test Agent", "Discover agents without a shared secret")
        node.openChat(agentID: "test")
        let chat = WSClient.instances.last!
        chat.frame(challenge)
        let params = chat.sent.last!["params"] as! [String: Any]
        check(params["scopes"] as? [String] == ["operator.read", "operator.write"], "Chat requests bounded access")
        check((params["auth"] as? [String: String])?["deviceToken"] == "chat-access", "Chat uses operator grant")
        hello(chat)
        check(chat.sent.last?["method"] as? String == "chat.history", "Open text chat without Telegram")
        node.stop(disableAutoConnect: false)
        check(chat.closed, "Close chat when Watch sleeps")
        node.resumeIfEnabled()
        check(node.voiceCredential()?.value == "chat-access", "Keep handoff on resume")
        check(node.applyPairing(url: "wss://different.test", bootstrapToken: "fresh"), "Replace pairing")
        check(node.voiceCredential() == nil && node.agents.isEmpty, "Never carry prior operator access across gateways")
        let next = WSClient.instances.last!
        next.frame(challenge)
        next.frame(["type": "res", "id": "connect", "ok": false, "error": [
            "code": "NOT_PAIRED", "details": ["code": "PAIRING_REQUIRED", "requestId": "full-request-id"]]])
        check(node.status == .pending && node.lastEvent.contains("devices approve full-request-id"), "Use full device approval command")
        print("PASS: gateway-only setup, scoped roster, chat, Talk, resume and approval")
    }

    @MainActor static func testNode() async {
        consent(true)
        let node = OpenClawNodeService()
        node.gatewayURL = "wss://gateway.test:18789"
        node.remoteURL = ""
        node.token = ""
        node.start()
        let original = WSClient.instances.last!
        original.frame(["type": "event", "event": "connect.challenge", "payload": ["nonce": "test-nonce"]])
        check(original.sent.first?["method"] as? String == "connect", "Challenge must produce a connect frame")
        await invoke(original, "system.notify")
        check(AgentAlertService.count == 0, "Do not execute commands before connection is authenticated")
        hello(original)

        AutoResponderStore.setConsent(.health, false)
        let denied = await invoke(original, "watch.heart")
        check(denied["ok"] as? Bool == false, "Consent denial must fail the invocation")
        check((denied["error"] as? [String: String])?["code"] == "PERMISSION_DENIED", "Structured permission error")
        check(denied["payloadJSON"] == nil, "Failure must not carry a success payload")
        check(StatusDataService.calls.isEmpty, "Denied node request touched sensors")

        let info = await invoke(original, "device.info")
        let details = try! JSONSerialization.jsonObject(with: Data((info["payloadJSON"] as! String).utf8)) as! [String: Any]
        check(original.sent.last?["method"] as? String == "node.invoke.result", "Reply through the gateway node")
        check(details["platform"] as? String == "ios" && details["app"] as? String == "AgentOnDemand" &&
              details["session"] as? String == AutoResponderStore.sessionId &&
              details["talk"] is [[String: Any]] && details.count == 4,
              "Basic device info should not include sensor data")
        check(StatusDataService.calls.isEmpty, "Basic info must not query sensors")
        print("PASS: iPhone device.info over node.invoke with health access disabled")
        let statusReply = await invoke(original, "device.status")
        let statusData = Data((statusReply["payloadJSON"] as? String ?? "").utf8)
        let status = try! JSONSerialization.jsonObject(with: statusData) as! [String: Any]
        check(status["talk"] is [[String: Any]] && status["telegram"] is [String: String],
              "Device status includes safe connection diagnostics")
        check(StatusDataService.calls == ["buildBatteryStatus"], "Device status may only read the battery")
        StatusDataService.calls.removeAll()
        print("PASS: iPhone device.status over node.invoke")

        consent(true)
        let review = DeviceActionReview.shared
        let link = #"{"url":"https://example.org/a"}"#
        let automatic = await invoke(original, "url.open", paramsJSON: link)
        check(automatic["ok"] as? Bool == true && review.pending == nil, "Default gateway actions run without prompting")
        check(SystemActionService.performed.map(\.kind) == [.link], "Perform the automatic action exactly once")
        SystemActionService.performed.removeAll()
        review.setMode(.disabled, for: .link)
        let off = await invoke(original, "url.open", paramsJSON: link)
        check((off["error"] as? [String: String])?["code"] == "PERMISSION_DENIED", "Disabled links stay blocked")
        review.foreground = true
        AutoResponderStore.setConsent(.location, false)
        let route = await invoke(original, "maps.navigate", paramsJSON: #"{"destination":"Station"}"#)
        check((route["error"] as? [String: String])?["code"] == "PERMISSION_DENIED", "Directions require location consent")
        AutoResponderStore.setConsent(.location, true)
        review.setMode(.ask, for: .link)
        await invoke(original, "url.open", paramsJSON: link)
        check(review.pending?.action.value == "https://example.org/a", "Preview the requested link")
        check(SystemActionService.performed.isEmpty, "No side effect before approval")
        review.answer(review.pending!.id, allow: true)
        await pause()
        check(SystemActionService.performed.count == 1 && review.pending == nil, "Allow exactly one handoff")
        let approved = original.sent.last?["params"] as? [String: Any]
        check(approved?["ok"] as? Bool == true, "Approved action should succeed")
        await invoke(original, "url.open", paramsJSON: link)
        review.answer(review.pending!.id, allow: false)
        await pause()
        let declined = original.sent.last?["params"] as? [String: Any]
        check((declined?["error"] as? [String: String])?["code"] == "USER_DENIED", "Report declined requests")
        check(SystemActionService.performed.count == 1, "Declining must not execute the request")
        review.shortcutName = "Lights"
        let mismatch = await invoke(original, "shortcuts.run", paramsJSON: #"{"name":"Another"}"#)
        check((mismatch["error"] as? [String: String])?["code"] == "PERMISSION_DENIED", "Only allow the saved Shortcut")
        let extra = await invoke(original, "shortcuts.run", paramsJSON: #"{"name":"Lights","input":"data"}"#)
        check((extra["error"] as? [String: String])?["code"] == "INVALID_PARAMS", "No Shortcut arguments")
        review.setMode(.ask, for: .reminder)
        await invoke(original, "reminders.add", paramsJSON: #"{"title":"Pack bag"}"#)
        check(review.pending?.action.kind == .reminder, "Review new reminders on the phone")
        AutoResponderStore.setConsent(.calendar, false)
        review.answer(review.pending!.id, allow: true)
        await pause()
        check(SystemActionService.performed.count == 1, "Recheck consent before saving the reminder")
        AutoResponderStore.setConsent(.calendar, true)
        print("PASS: iPhone automatic, disabled and one-time approval modes, consent and decline over node.invoke")

        let success = await invoke(original, "battery.get")
        check(success["ok"] as? Bool == true && success["payloadJSON"] != nil, "Successful node result")
        StatusDataService.unavailable.insert("getCurrentHeartRate")
        let missing = await invoke(original, "heart.get")
        check(missing["ok"] as? Bool == false, "Missing sensor data must fail")
        let unknown = await invoke(original, "unknown.command")
        check((unknown["error"] as? [String: String])?["code"] == "UNSUPPORTED_COMMAND", "Unknown command must fail")
        let bad = await invoke(original, "system.notify", paramsJSON: "not json")
        check((bad["error"] as? [String: String])?["code"] == "INVALID_PARAMS", "Invalid params must fail")
        check(AgentAlertService.count == 0, "Malformed params must not trigger the action")

        await invoke(original, "url.open", paramsJSON: link)
        check(review.pending != nil, "Pending action before disconnect")
        original.onClose?("network lost")
        await pause()
        check(review.pending == nil && SystemActionService.performed.count == 1, "Cancel pending actions on disconnect")
        check(node.status == .error && original.closed, "Lost connection must close and enter retry state")
        let reconnected = await waitUntil(timeout: 3) {
            WSClient.instances.last! !== original && node.status == .connecting
        }
        let replacement = WSClient.instances.last!
        check(reconnected, "Network failure must reconnect")
        hello(original)
        check(node.status == .connecting, "Old socket must not authenticate a new connection")
        hello(replacement)
        replacement.onWaiting?("route disappeared")
        check(node.status == .error && replacement.closed, "A connected socket losing its route must retry")
        node.stop()
        let count = WSClient.instances.count
        await pause(1.2)
        check(WSClient.instances.count == count && node.status == .idle, "Stop must cancel pending retries")
        check(!node.isAutoConnect, "Explicit disconnect must disable automatic reconnect")

        node.start()
        let rejected = WSClient.instances.last!
        rejected.frame(["type": "res", "id": "connect", "ok": false, "error": ["code": "AUTH_FAILED", "message": "invalid credential"]])
        rejected.onClose?(nil)
        let rejectedCount = WSClient.instances.count
        await pause(1.2)
        check(WSClient.instances.count == rejectedCount, "Credential rejection must not retry endlessly")

        node.stop()
        node.start()
        let stalled = WSClient.instances.last!
        // Dispatch timers may be coalesced, especially under build load. Wait
        // for each observable transition rather than racing a fixed sleep.
        let timedOut = await waitUntil(timeout: 20) { stalled.closed }
        check(timedOut, "A stalled handshake must time out")
        let retried = await waitUntil(timeout: 3) { WSClient.instances.last! !== stalled }
        check(retried && node.status == .connecting, "A timed-out handshake must reconnect")
        node.stop(disableAutoConnect: false)
        check(node.isAutoConnect, "Temporary watch suspension must preserve automatic reconnect")
        node.stop()

        // OpenClaw token migration from legacy plaintext stores into Keychain
        KeychainService.values.removeValue(forKey: "ocGatewayToken")
        KeychainService.values.removeValue(forKey: "ocDeviceToken")
        TestKeyValueStore.default.set("LEGACY_GW_TOKEN", forKey: "ocGatewayToken")
        UserDefaults.standard.set("LEGACY_DEV_TOKEN", forKey: "ocDeviceToken")
        check(node.token == "LEGACY_GW_TOKEN", "Legacy gateway token must migrate to Keychain")
        check(TestKeyValueStore.default.string(forKey: "ocGatewayToken") == nil, "Legacy iCloud KV gateway token must be scrubbed")
        check(node.deviceToken == "LEGACY_DEV_TOKEN", "Legacy device token must migrate to Keychain")
        check(UserDefaults.standard.string(forKey: "ocDeviceToken") == nil, "Legacy UserDefaults device token must be scrubbed")
        node.resetSetup()
        check(KeychainService.loadString(forKey: "ocGatewayToken", synchronizable: true) == nil, "resetSetup must clear Keychain gateway token")
        check(KeychainService.loadString(forKey: "ocDeviceToken") == nil, "resetSetup must clear Keychain device token")

        // Proactive Wi-Fi <-> Cellular failover via NWPathMonitor handler
        node.gatewayURL = "ws://192.168.1.50:18789"
        node.remoteURL = "wss://tunnel.test"
        node.start()
        let beforeSwitch = WSClient.instances.last!
        hello(beforeSwitch)
        node.handleNetworkPathChange(satisfied: true, isLocalInterface: true)
        if node.status != .connected { hello(WSClient.instances.last!) }
        let wifiSocket = WSClient.instances.last!
        node.handleNetworkPathChange(satisfied: true, isLocalInterface: false)
        let cellularSocket = WSClient.instances.last!
        check(cellularSocket !== wifiSocket && wifiSocket.closed, "Leaving Wi-Fi must immediately re-dial the failover route")
        check(node.connectedViaRemote, "Cellular failover must use remoteURL")
        hello(cellularSocket)
        node.handleNetworkPathChange(satisfied: true, isLocalInterface: true)
        let backHomeSocket = WSClient.instances.last!
        check(backHomeSocket !== cellularSocket && cellularSocket.closed, "Returning to Wi-Fi must recheck LAN gateway")
        node.stop()
    }

    static func hello(_ client: WSClient) {
        client.frame(["type": "res", "id": "connect", "ok": true, "payload": [:]])
    }

    @MainActor @discardableResult static func invoke(_ client: WSClient, _ command: String, paramsJSON: String = "{}") async -> [String: Any] {
        client.frame(["type": "event", "event": "node.invoke.request", "payload": ["id": UUID().uuidString, "nodeId": "test-node", "command": command, "paramsJSON": paramsJSON]])
        await pause()
        return client.sent.last?["params"] as? [String: Any] ?? [:]
    }

    @MainActor static func testVoice() {
        let voice = VoiceHarness()
        voice.start()
        let original = WSClient.instances.last!
        check(voice.listeningWhileConnecting && voice.engine.running, "Live records locally while connecting")
        let early = Data(repeating: 3, count: 9602)
        voice.captureEarly(early)
        check(original.sentAudio.isEmpty, "Keep early Live audio local until the socket opens")
        original.onOpen?()
        check(voice.state == .live && voice.engine.running && !voice.listeningWhileConnecting, "Keep capturing after open")
        original.onOpen?()
        check(original.sentAudio == early, "Send early Live audio once, including the final partial chunk")
        original.onClose?("test failure")
        check(voice.state == .error && !voice.engine.running, "Failure stops microphone capture")
        check(voice.engine.inputNode.removals == 1 && original.closed, "Failure removes tap and closes socket")
        voice.start()
        let replacement = WSClient.instances.last!
        check(replacement !== original && voice.state == .connecting, "Talk retries from error")
        replacement.onOpen?()
        original.onClose?("stale close")
        check(voice.state == .live && voice.engine.running, "Old callbacks cannot stop a new voice session")
        voice.start()
        check(voice.state == .live, "Repeated start must not corrupt a live session")
        voice.stop()
        check(voice.state == .idle && !voice.engine.running, "Explicit stop releases resources")
        voice.failCapture = true
        voice.start()
        WSClient.instances.last!.onOpen?()
        check(voice.state == .error && !voice.engine.running, "Partial capture setup is cleaned up")
        voice.failCapture = false
        voice.start()
        voice.captureEarly(early)
        WSClient.instances.last!.onWaiting?("unreachable")
        check(voice.state == .error && !voice.engine.running, "Unreachable connection is retryable")
        voice.start()
        let retry = WSClient.instances.last!
        retry.onOpen?()
        check(retry.sentAudio.isEmpty, "Never upload a failed connection's buffered audio on retry")
        voice.stop()

        voice.pttConnect(agentId: "test-agent")
        let ptt = WSClient.instances.last!
        voice.pttResumeAudio()
        check(!voice.engine.running, "PTT waits for the socket")
        ptt.onOpen?()
        check(voice.engine.running, "PTT starts when both resources are ready")
        let deactivations = AVAudioSession.instance.deactivations
        ptt.onClose?("ptt failed")
        check(!voice.engine.running && voice.state == .error, "PTT socket failure stops capture")
        check(AVAudioSession.instance.deactivations == deactivations, "Do not deactivate the system-owned PTT session")
        voice.pttDisconnect()
    }
}
