//
//  WebSocketTransport.swift
//  AgentCore
//
//  Platform-neutral WebSocket transport protocol. Apple targets use WSClient
//  (Network.framework); Android/Linux ports supply their own transport (e.g.
//  OkHttp or SwiftNIO) and reuse OpenClawTalkRelay unchanged.
//

import Foundation

public protocol WebSocketTransport: AnyObject {
    var onOpen: (() -> Void)? { get set }
    var onText: ((String) -> Void)? { get set }
    var onData: ((Data) -> Void)? { get set }
    var onClose: ((String?) -> Void)? { get set }
    var onWaiting: ((String) -> Void)? { get set }

    func connect(url: URL, headers: [(String, String)])
    func sendText(_ string: String)
    func sendData(_ data: Data)
    func close()
}

public extension WebSocketTransport {
    func connect(url: URL) { connect(url: url, headers: []) }
}
