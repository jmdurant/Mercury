//
//  OpenClawProtocol.swift
//  AgentCore
//
//  Pure protocol, cryptographic signing, URL validation, and routing helpers
//  shared by the iOS app, Watch app, and AgentCore unit tests.
//

import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

public enum OpenClawSetupCode {
    /// A combined phone-and-watch code also carries a second single-use
    /// bootstrap token for the watch, which has no camera.
    public static func watchBootstrapToken(_ raw: String) -> String? {
        guard decode(raw) != nil else { return nil }
        var b64 = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b64.count % 4 != 0 { b64 += "=" }
        guard let data = Data(base64Encoded: b64),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = obj["watchBootstrapToken"] as? String,
              !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return token
    }


    /// Decode a base64url setup code into its `{url, bootstrapToken}` parts.
    public static func decode(_ raw: String) -> (url: String, bootstrapToken: String)? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var b64 = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b64.count % 4 != 0 { b64 += "=" }
        guard let data = Data(base64Encoded: b64),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let url = obj["url"] as? String, OpenClawNetworkPolicy.gatewayURL(url) != nil,
              let token = obj["bootstrapToken"] as? String,
              !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return (url, token)
    }
}

public enum OpenClawNetworkPolicy {
    /// True for hosts on the local network (private IPv4 or mDNS `.local`),
    /// where Bonjour discovery can establish whether we are at home.
    public static func isPrivateLANHost(_ host: String) -> Bool {
        if host.hasSuffix(".local") { return true }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4, parts.allSatisfy({ UInt8($0).map { String($0) } == String($0) }),
              let a = Int(parts[0]), let b = Int(parts[1]) else { return false }
        if a == 10 { return true }
        if a == 192 && b == 168 { return true }
        if a == 172 && (16...31).contains(b) { return true }
        return false
    }

    public static func gatewayURL(_ raw: String, remote: Bool = false) -> URL? {
        guard !raw.contains(where: { $0.isWhitespace }),
              let url = validWebSocketURL(raw), let host = url.host,
              url.user == nil, url.password == nil, url.fragment == nil else { return nil }
        if url.scheme == "wss" { return url }
        guard !remote, isPrivateLANHost(host) || host == "localhost" || host == "127.0.0.1" else { return nil }
        return url
    }

    /// Validates a ws:// or wss:// gateway URL with a legal port range.
    public static func validWebSocketURL(_ raw: String) -> URL? {
        guard let url = URL(string: raw),
              let host = url.host, !host.isEmpty,
              url.scheme == "ws" || url.scheme == "wss",
              (1...65535).contains(url.port ?? (url.scheme == "wss" ? 443 : 80)) else { return nil }
        return url
    }
}

/// Only an explicit press or unmuted hands-free call can forward mic samples.
public enum ConversationInput {
    case handsFree, muted, held, released

    public var captures: Bool { self == .handsFree || self == .held }
    public var pushToTalk: Bool { self == .held || self == .released }

    /// Realtime providers detect the end of a turn from PCM silence. Finish the
    /// turn without keeping the microphone open while waiting for the response.
    public static func silence(sampleRate: Int) -> Data {
        // 1 s of mono PCM16: longer than the voice VAD's end-of-turn silence
        // (850 ms), so a recorded turn ends without waiting for an idle
        // timeout, and still one upload request at 24 kHz.
        Data(count: sampleRate * 2)
    }
}

public enum OpenClawVoiceRouting {
    public static func conversationKey(agentID: String) -> String {
        let id = agentID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return (id.isEmpty ? "" : "agent:\(id):") + "agentondemand-chat"
    }

    /// Default custom voice server port on a shared gateway host.
    public static let defaultVoicePort = 8795

    /// Derive the custom voice server URL from the node's gateway host.
    public static func voiceURL(fromGateway gatewayURL: String, port: Int = defaultVoicePort) -> String? {
        guard var comps = URLComponents(string: gatewayURL),
              comps.host != nil, comps.scheme?.hasPrefix("ws") == true else { return nil }
        comps.port = port
        comps.path = ""
        comps.query = nil
        return comps.string
    }

    /// A stable agent id derived from a chat title (e.g. "Nurse Claw 🩺" -> "nurse-claw").
    public static func defaultAgentId(fromTitle title: String) -> String {
        let lowered = title.lowercased()
        var out = ""
        var lastDash = false
        for ch in lowered {
            if ch.isLetter || ch.isNumber {
                out.append(ch); lastDash = false
            } else if ch == " " || ch == "-" || ch == "_" {
                if !out.isEmpty && !lastDash { out.append("-"); lastDash = true }
            }
        }
        while out.hasSuffix("-") { out.removeLast() }
        return out
    }

    /// Normalize a chat title or agent display name for fuzzy name matching.
    public static func normalizeName(_ title: String) -> String {
        title.lowercased().filter { $0.isLetter || $0.isNumber }
    }
}

public enum OpenClawInvocation {
    /// Errors belong in the protocol envelope, not in a successful payload.
    public static func resultEnvelope(id: String, nodeId: String, result: [String: Any]) -> [String: Any] {
        var envelope: [String: Any] = ["id": id, "nodeId": nodeId]
        if let message = result["error"] as? String {
            envelope["ok"] = false
            envelope["error"] = ["code": result["code"] as? String ?? "UNAVAILABLE", "message": message]
        } else if let data = try? JSONSerialization.data(withJSONObject: result) {
            envelope["ok"] = true
            envelope["payloadJSON"] = String(decoding: data, as: UTF8.self)
        } else {
            envelope["ok"] = false
            envelope["error"] = ["code": "INTERNAL_ERROR", "message": "Could not encode command result"]
        }
        return envelope
    }
}

public enum OpenClawSigning {
    public static func deviceId(for publicKey: Curve25519.Signing.PublicKey) -> String {
        SHA256.hash(data: publicKey.rawRepresentation).map { String(format: "%02x", $0) }.joined()
    }

    public static func base64url(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Platform and device family as OpenClaw signs them: trimmed, with ASCII
    /// capitals lowered (`normalizeDeviceMetadataForAuth`). The connect frame
    /// still carries the original spelling, for example "iPhone".
    public static func normalizedMetadata(_ value: String) -> String {
        String(String.UnicodeScalarView(value.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.map {
            ("A"..."Z").contains($0) ? Unicode.Scalar($0.value + 32)! : $0
        }))
    }

    /// v3 signature payload, byte-identical to OpenClaw's `buildDeviceAuthPayloadV3`.
    public static func v3Payload(
        deviceId: String,
        clientId: String,
        mode: String,
        role: String,
        scopes: [String],
        signedAtMs: Int64,
        credential: String,
        nonce: String,
        platform: String,
        deviceFamily: String
    ) -> String {
        [
            "v3", deviceId, clientId, mode, role, scopes.joined(separator: ","),
            String(signedAtMs), credential, nonce,
            normalizedMetadata(platform), normalizedMetadata(deviceFamily),
        ].joined(separator: "|")
    }
}

/// Additional operator access returned by the gateway during mobile bootstrap.
/// Kept separately from the node grant, which must never be used as an operator.
public struct OpenClawOperatorGrant: Codable {
    public let gateway: String
    public let token: String
    public let scopes: [String]

    public static func handoff(auth: [String: Any]?, gateway: String,
                               bootstrap: Bool, url: URL?) -> Self? {
        guard bootstrap, let url, OpenClawNetworkPolicy.gatewayURL(url.absoluteString) != nil,
              auth?["role"] as? String == "node",
              let grants = auth?["deviceTokens"] as? [[String: Any]] else { return nil }
        for grant in grants where grant["role"] as? String == "operator" {
            guard let token = grant["deviceToken"] as? String, !token.isEmpty,
                  let scopes = grant["scopes"] as? [String], !scopes.isEmpty else { continue }
            return Self(gateway: gateway, token: token, scopes: scopes)
        }
        return nil
    }

    public func allows(_ scope: String) -> Bool {
        scopes.contains(scope) || scopes.contains("operator.admin")
            || (scopes.contains("operator.write") && ["operator.read", "operator.talk"].contains(scope))
    }

    public static func load(_ data: Data?, gateway: String) -> Self? {
        guard let data, let grant = try? JSONDecoder().decode(Self.self, from: data),
              grant.gateway == gateway, !grant.token.isEmpty else { return nil }
        return grant
    }
}

public enum OpenClawPairing {
    public static func instructions(requestId: String?) -> String {
        let request = requestId.flatMap { id in
            id.range(of: "^[A-Za-z0-9][A-Za-z0-9_-]{0,127}\\z", options: .regularExpression) == nil ? nil : id
        } ?? "<requestId>"
        return "Check openclaw devices list on the gateway. After verifying this device, run openclaw devices approve \(request)."
    }

    public static func rejection(_ error: [String: Any]) -> (pending: Bool, expired: Bool, message: String) {
        let details = error["details"] as? [String: Any]
        let code = ((details?["code"] as? String) ?? (error["code"] as? String) ?? "").uppercased()
        let message = error["message"] as? String ?? "Gateway rejected the connection."
        if code.contains("BOOTSTRAP") || code == "PAIRING_EXPIRED" {
            return (false, true, "Setup code expired or invalid. Use a fresh code from openclaw qr.")
        }
        if code == "PAIRING_REJECTED" { return (false, false, message) }
        if code == "PAIRING_REQUIRED" || code == "NOT_PAIRED" ||
            message.lowercased().contains("pairing required") || message.lowercased().contains("approval required") {
            return (true, false, instructions(requestId: details?["requestId"] as? String))
        }
        return (false, false, message)
    }
}
