import Observation

public struct TelegramReaction: Codable, Hashable, Sendable {
    public let emoji: String
    public let count: Int
    public let chosen: Bool

    public init(emoji: String, count: Int, chosen: Bool) {
        self.emoji = emoji
        self.count = count
        self.chosen = chosen
    }

    public var label: String { (chosen ? "✓ " : "") + emoji + (count > 0 ? " \(count)" : "") }

    /// Keep selected emoji removable even if the chat's allowed set has changed.
    public static func options(current: [Self], allowed: [String]) -> [Self] {
        var seen = Set<String>()
        return (current.filter(\.chosen).map(\.emoji) + allowed).compactMap { emoji in
            guard !emoji.isEmpty, emoji != "?", seen.insert(emoji).inserted else { return nil }
            return current.first { $0.emoji == emoji } ?? Self(emoji: emoji, count: 0, chosen: false)
        }
    }
}

@MainActor @Observable
public final class TelegramReactionPicker {
    public let chat: Int64
    public let message: Int64
    public private(set) var choices: [TelegramReaction] = []
    public private(set) var busy = false
    public private(set) var error: String?

    public init(chat: Int64, message: Int64) {
        self.chat = chat
        self.message = message
    }

    public func load(_ fetch: (Int64, Int64) async throws -> [TelegramReaction]) async {
        guard !busy else { return }
        busy = true
        error = nil
        defer { busy = false }
        do {
            choices = try await fetch(chat, message)
        } catch {
            self.error = "Couldn’t load reactions."
        }
    }

    public func choose(_ choice: TelegramReaction,
                       apply: (Int64, Int64, String, Bool) async throws -> Void) async -> Bool {
        guard !busy, choices.contains(choice) else { return false }
        busy = true
        error = nil
        defer { busy = false }
        do {
            try await apply(chat, message, choice.emoji, choice.chosen)
            return true
        } catch {
            self.error = "Telegram couldn’t change this reaction. Try again."
            return false
        }
    }
}
