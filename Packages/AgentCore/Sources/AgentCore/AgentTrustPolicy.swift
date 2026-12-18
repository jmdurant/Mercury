//
//  AgentTrustPolicy.swift
//  AgentCore
//
//  Pure consent mapping and URL safety rules shared across Telegram #-commands,
//  natural-language auto-replies, WatchConnectivity relay, and OpenClaw node invokes.
//

import Foundation

public enum AgentConsent: String, CaseIterable, Identifiable, Sendable {
    case health, location, calendar, media, actions
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .health: return "Health"
        case .location: return "Location"
        case .calendar: return "Calendar"
        case .media: return "Media"
        case .actions: return "Actions (call, remind, open)"
        }
    }
}

public enum AgentTrustPolicy {
    /// Only allow http/https URLs with a non-empty host for agent `#open`
    /// actions (blocks tel:, facetime:, sms:, file:, and custom app schemes).
    public static func allowedOpenURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else {
            return nil
        }
        return url
    }

    /// Exact command names avoid alias collisions (e.g. `#cal` vs `#call`).
    /// Composite snapshots require every category they include, on either transport.
    public static func requiredConsents(for command: String) -> Set<AgentConsent> {
        let name = command.lowercased().split(whereSeparator: { $0.isWhitespace }).first.map(String.init) ?? ""
        switch name {
        case "#status", "#full", "#dump":
            return [.health, .location, .calendar, .media]
        case "#json", "health.snapshot", "watch.health":
            return [.health, .location]
        case "#health", "#heart", "#hr", "#heartrate", "#steps", "#sleep", "#workout",
             "#rings", "#activity", "#o2", "#oxygen", "#noise", "#temp", "#vo2",
             "#distance", "#dist", "#speed", "#respiratory", "#breathing",
             "heart.get", "steps.get", "sleep.get", "workout.get",
             "watch.heart", "watch.temp", "watch.o2", "watch.rings":
            return [.health]
        case "#location", "#loc", "#weather", "#altitude", "#alt", "location.get", "weather.get":
            return [.location]
        case "#calendar", "#cal", "#reminder", "#reminders", "calendar.get":
            return [.calendar]
        case "#music", "#playing":
            return [.media]
        case "#play":
            return [.media, .actions]
        case "#navigate", "#directions", "maps.navigate":
            return [.location, .actions]
        case "#remind", "reminders.add":
            return [.calendar, .actions]
        case "#call", "#open", "#alert", "#notify", "system.notify", "url.open", "shortcuts.run", "app.launch":
            return [.actions]
        default:
            return []
        }
    }

    public static func consentDenial(
        requiring categories: Set<AgentConsent>,
        isConsented: (AgentConsent) -> Bool
    ) -> String? {
        let denied = AgentConsent.allCases.filter { categories.contains($0) && !isConsented($0) }
        guard !denied.isEmpty else { return nil }
        return denied.map(\.label).joined(separator: ", ") + " access is disabled"
    }
}
