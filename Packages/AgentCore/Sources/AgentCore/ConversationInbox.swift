import Foundation
import Observation

/// Local presentation choices only. A link never grants automation access or
/// moves messages between services. There is at most one chat per agent.
@MainActor @Observable
public final class ConversationInbox {
    public static let shared = ConversationInbox()

    private struct Preferences: Codable {
        var pins: Set<String> = []
        var links: [String: Int64] = [:]
    }

    private let save: (String, String) -> Void
    private static let key = "conversationInbox.v1"
    private var preferences: [String: Preferences] {
        didSet {
            if let data = try? JSONEncoder().encode(preferences) {
                save(Self.key, String(decoding: data, as: UTF8.self))
            }
        }
    }

    public convenience init(defaults: UserDefaults = .standard) {
        self.init(load: { defaults.string(forKey: $0) }, save: { defaults.set($1, forKey: $0) })
    }

    public init(load: (String) -> String?, save: @escaping (String, String) -> Void) {
        self.save = save
        preferences = load(Self.key).flatMap {
            try? JSONDecoder().decode([String: Preferences].self, from: Data($0.utf8))
        } ?? [:]
    }

    public func isPinned(_ agent: String, gateway: String) -> Bool {
        preferences[gateway]?.pins.contains(agent) == true
    }

    public func togglePin(_ agent: String, gateway: String) {
        if isPinned(agent, gateway: gateway) {
            preferences[gateway]?.pins.remove(agent)
        } else {
            preferences[gateway, default: Preferences()].pins.insert(agent)
        }
    }

    public func linkedChat(_ agent: String, gateway: String) -> Int64? {
        preferences[gateway]?.links[agent]
    }

    public func linkedAgent(_ chat: Int64, gateway: String) -> String? {
        preferences[gateway]?.links.first { $0.value == chat }?.key
    }

    public func link(chat: Int64, to agent: String?, gateway: String) {
        var current = preferences[gateway] ?? Preferences()
        current.links = current.links.filter { $0.value != chat }
        if let agent, !agent.isEmpty { current.links[agent] = chat }
        preferences[gateway] = current
    }

    public func clearTelegramLinks() {
        preferences = preferences.mapValues { value in Preferences(pins: value.pins) }
    }
}
