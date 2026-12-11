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
    /// Decode a base64url setup code into its `{url, bootstrapToken}` parts.
    public static func decode(_ raw: String) -> (url: String, bootstrapToken: String)? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var b64 = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b64.count % 4 != 0 { b64 += "=" }
        guard let data = Data(base64Encoded: b64),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let url = obj["url"] as? String, url.hasPrefix("ws") else { return nil }
        return (url, (obj["bootstrapToken"] as? String) ?? "")
    }
}

public enum OpenClawNetworkPolicy {
    /// True for hosts on the local network (private IPv4 or mDNS `.local`),
    /// where Bonjour discovery can establish whether we are at home.
    public static func isPrivateLANHost(_ host: String) -> Bool {
        if host.hasSuffix(".local") { return true }
        let parts = host.split(separator: ".")
        guard parts.count == 4, parts.allSatisfy({ Int($0) != nil }),
              let a = Int(parts[0]), let b = Int(parts[1]) else { return false }
        if a == 10 { return true }
        if a == 192 && b == 168 { return true }
        if a == 172 && (16...31).contains(b) { return true }
        return false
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

public enum OpenClawVoiceRouting {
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
            String(signedAtMs), credential, nonce, platform, deviceFamily,
        ].joined(separator: "|")
    }
}
