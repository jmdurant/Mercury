//
//  OpenClawWatchHTTP.swift
//  AgentCore
//
//  OpenClaw's HTTPS node transport for Apple Watch (/api/nodes/watch/*).
//  watchOS blocks WebSockets outside an audio or CallKit session (TN3135), so a
//  standalone watch pairs and stays reachable over plain HTTPS long-polling.
//  The gateway only accepts the canonical watch identity on this path.
//

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum OpenClawWatchHTTP {
    public static let clientId = "openclaw-watchos"
    public static let platform = "watchOS"
    public static let deviceFamily = "Apple Watch"
    /// The only commands the gateway accepts from a watch node.
    public static let commands = ["device.info", "device.status", "system.notify"]
    /// The gateway holds a poll open for 20 s; the request timeout must outlast it.
    public static let pollRequestTimeout: TimeInterval = 40

    /// https://host[:port]/api/nodes/watch for a ws(s):// or http(s):// gateway URL.
    public static func baseURL(gateway: URL) -> URL? {
        guard var parts = URLComponents(url: gateway, resolvingAgainstBaseURL: false),
              let host = parts.host, !host.isEmpty else { return nil }
        switch parts.scheme?.lowercased() {
        case "wss", "https": parts.scheme = "https"
        case "ws", "http": parts.scheme = "http"
        default: return nil
        }
        parts.path = "/api/nodes/watch"
        parts.query = nil
        parts.fragment = nil
        return parts.url
    }

    public static func request(_ base: URL, _ endpoint: String, bearer: String? = nil,
                               body: [String: Any]? = nil, timeout: TimeInterval = 20,
                               headers: [(String, String)] = []) -> URLRequest? {
        var request = URLRequest(url: base.appendingPathComponent(endpoint), timeoutInterval: timeout)
        request.httpMethod = endpoint == "challenge" ? "GET" : "POST"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let bearer { request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization") }
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        if request.httpMethod == "POST" {
            guard let data = try? JSONSerialization.data(withJSONObject: body ?? [:]) else { return nil }
            request.httpBody = data
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    public enum Failure: Error, Equatable {
        case unauthorized
        case rateLimited(retryAfter: TimeInterval?)
        case rejected(String)
        case server(Int)
        case malformed

        public var message: String {
            switch self {
            case .unauthorized: return "Gateway refused this watch."
            case .rateLimited: return "Gateway is rate limiting this watch. Retrying shortly."
            case .rejected(let message): return "Gateway rejected the watch: \(message)"
            case .server(let status): return "Gateway error \(status)."
            case .malformed: return "Unexpected reply from the gateway."
            }
        }

        static func from(status: Int, data: Data, retryAfter: String? = nil) -> Failure {
            switch status {
            case 401: return .unauthorized
            case 429: return .rateLimited(retryAfter: retryAfter.flatMap(TimeInterval.init))
            case 400...499:
                let error = (json(data)?["error"] as? [String: Any])?["message"] as? String
                return .rejected(error ?? "HTTP \(status)")
            default: return .server(status)
            }
        }
    }

    public static func challengeNonce(status: Int, data: Data) -> Result<String, Failure> {
        guard status == 200 else { return .failure(.from(status: status, data: data)) }
        guard let body = json(data), body["ok"] as? Bool == true,
              let nonce = body["nonce"] as? String, !nonce.isEmpty else { return .failure(.malformed) }
        return .success(nonce)
    }

    /// Connect params for the canonical watch node. `sign` returns the base64url
    /// Ed25519 signature of the v3 payload it is given.
    public static func connectParams(deviceId: String, publicKey: String, displayName: String,
                                     signedAtMs: Int64, nonce: String, authField: String,
                                     credential: String, sign: (String) -> String?) -> [String: Any]? {
        guard authField == "bootstrapToken" || authField == "deviceToken", !credential.isEmpty else { return nil }
        let payload = OpenClawSigning.v3Payload(
            deviceId: deviceId, clientId: clientId, mode: "node", role: "node", scopes: [],
            signedAtMs: signedAtMs, credential: credential, nonce: nonce,
            platform: platform, deviceFamily: deviceFamily)
        guard let signature = sign(payload) else { return nil }
        return [
            "minProtocol": 4, "maxProtocol": 4,
            "client": ["id": clientId, "displayName": displayName, "version": "1.0.0",
                       "platform": platform, "deviceFamily": deviceFamily, "mode": "node",
                       "instanceId": deviceId],
            "role": "node", "scopes": [String](), "caps": [String](), "commands": commands,
            "device": ["id": deviceId, "publicKey": publicKey, "signature": signature,
                       "signedAt": signedAtMs, "nonce": nonce],
            "auth": [authField: credential],
        ]
    }

    public struct Session {
        public let sessionToken: String
        public let nodeToken: String
        public let nodeId: String
        /// Shaped like a WebSocket connect's auth block, for OpenClawOperatorGrant.handoff.
        public let auth: [String: Any]
    }

    public static func session(status: Int, data: Data) -> Result<Session, Failure> {
        guard status == 200 else { return .failure(.from(status: status, data: data)) }
        guard let body = json(data), body["ok"] as? Bool == true,
              let sessionToken = body["sessionToken"] as? String, !sessionToken.isEmpty,
              let nodeToken = body["deviceToken"] as? String, !nodeToken.isEmpty,
              let nodeId = body["nodeId"] as? String else { return .failure(.malformed) }
        var auth: [String: Any] = ["role": "node", "deviceToken": nodeToken]
        if let grants = body["deviceTokens"] as? [[String: Any]] { auth["deviceTokens"] = grants }
        return .success(Session(sessionToken: sessionToken, nodeToken: nodeToken, nodeId: nodeId, auth: auth))
    }

    public enum Poll {
        case event(name: String, payload: [String: Any])
        /// Nothing happened within the poll window; poll again.
        case idle
        /// The session is over (expired, replaced, device removed): connect again.
        case ended
        case failed(Failure)
    }

    public static func poll(status: Int, data: Data) -> Poll {
        switch status {
        case 200:
            guard let body = json(data), body["ok"] as? Bool == true else { return .failed(.malformed) }
            guard let event = body["event"] as? [String: Any] else { return .idle }
            guard let name = event["event"] as? String else { return .failed(.malformed) }
            return .event(name: name, payload: event["payload"] as? [String: Any] ?? [:])
        case 409: return .idle   // a newer poll took over this slot
        case 401: return .ended
        default: return .failed(.from(status: status, data: data))
        }
    }

    private static func json(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}
