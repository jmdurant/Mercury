import Observation

/// TDLib treats local deletion and revocation as independent permissions.
public struct TelegramDeletionRights: Codable, Equatable, Sendable {
    public let onlyMe: Bool
    public let everyone: Bool

    public init(onlyMe: Bool, everyone: Bool) {
        self.onlyMe = onlyMe
        self.everyone = everyone
    }

    public func allows(revoke: Bool) -> Bool { revoke ? everyone : onlyMe }
}

@MainActor @Observable
public final class TelegramDeletion {
    public let chat: Int64
    public let message: Int64
    public private(set) var rights: TelegramDeletionRights?
    public private(set) var busy = false
    public private(set) var finished = false
    public private(set) var error: String?

    public init(chat: Int64, message: Int64) {
        self.chat = chat
        self.message = message
    }

    public func load(_ fetch: (Int64, Int64) async throws -> TelegramDeletionRights) async {
        guard !busy, !finished else { return }
        busy = true
        defer { busy = false }
        rights = nil
        error = nil
        do {
            guard chat != 0, message != 0 else { throw CancellationError() }
            rights = try await fetch(chat, message)
        } catch {
            self.error = "Couldn’t check deletion permissions."
        }
    }

    public func confirm(revoke: Bool, fetch: (Int64, Int64) async throws -> TelegramDeletionRights,
                        send: (Int64, Int64, Bool) async throws -> Void) async -> Bool {
        guard !busy, !finished, rights?.allows(revoke: revoke) == true else { return false }
        busy = true
        defer { busy = false }
        do {
            rights = try await fetch(chat, message)
            guard rights?.allows(revoke: revoke) == true else {
                error = "Telegram no longer allows that choice."
                return false
            }
            try Task.checkCancellation()
            try await send(chat, message, revoke)
            finished = true
            error = nil
            return true
        } catch {
            rights = nil
            self.error = "Couldn’t confirm deletion. Check the chat before retrying."
            return false
        }
    }
}
