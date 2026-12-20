import Foundation

/// When each step of starting Talk happened, for the last five sessions.
/// device.info and device.status carry it, so a slow "Connecting" can be read
/// from the gateway instead of guessed at. Step names and offsets only.
public final class TalkConnectTimings {
    public static let shared = TalkConnectTimings()
    public init() {}
    private let lock = NSLock()
    private var sessions: [(started: Foundation.Date, steps: [String])] = []
    private var current: Foundation.Date?

    public func begin(_ kind: String, _ input: String) {
        lock.lock()
        defer { lock.unlock() }
        let now = Foundation.Date()
        current = now
        sessions.append((now, ["start \(kind) \(input)"]))
        if sessions.count > 5 { sessions.removeFirst(sessions.count - 5) }
    }

    public func mark(_ step: String) {
        lock.lock()
        defer { lock.unlock() }
        guard let started = current, !sessions.isEmpty, sessions[sessions.count - 1].steps.count < 24 else { return }
        let ms = Int(Foundation.Date().timeIntervalSince(started) * 1000)
        sessions[sessions.count - 1].steps.append("\(step) +\(ms)ms")
    }

    /// Records the outcome once; later calls (teardown after ready) are ignored.
    public func finish(_ outcome: String) {
        mark(outcome)
        lock.lock()
        current = nil
        lock.unlock()
    }

    public func snapshot() -> [[String: Any]] {
        lock.lock()
        defer { lock.unlock() }
        let iso = ISO8601DateFormatter()
        return sessions.map { ["started": iso.string(from: $0.started), "steps": $0.steps] }
    }
}
