import Foundation

/// Calendar provider results distinguish a successful empty query from a denied or failed one.
public enum CalendarAvailability: Equatable, Sendable {
    case available(String), empty, denied, unavailable

    private struct Schedule: Decodable {
        struct Meeting: Decodable {
            let start: Int64
            let end: Int64
            let title: String
        }
        let now: Int64
        let zone: String
        let meetings: [Meeting]
    }

    public static func read(_ raw: String) -> Self {
        if raw == "denied" { return .denied }
        guard let schedule = try? JSONDecoder().decode(Schedule.self, from: Data(raw.utf8)),
              let zone = TimeZone(identifier: schedule.zone) else { return .unavailable }
        let formatter = DateFormatter()
        formatter.timeZone = zone
        formatter.timeStyle = .short
        func time(_ ms: Int64) -> String {
            formatter.string(from: Date(timeIntervalSince1970: Double(ms) / 1000))
        }
        let events = schedule.meetings.filter { $0.end > schedule.now && $0.end > $0.start }
            .sorted { $0.start < $1.start }
        guard let first = events.first else { return .empty }
        if first.start > schedule.now {
            return .available("Free until \(time(first.start)) (\(first.title.isEmpty ? "meeting" : first.title))")
        }
        var end = first.end
        var multiple = false
        for event in events.dropFirst() {
            let gap = (Double(event.start) - Double(end)) / 60_000
            if gap >= 15 {
                let title = event.title.isEmpty ? "next meeting" : event.title
                return .available("Free at \(time(end)) for \(Int(gap)) min before \(title)")
            }
            end = max(end, event.end)
            multiple = true
        }
        return .available((multiple ? "In meetings until " : "Free after ") + time(end))
    }

    public var message: String {
        switch self {
        case .available(let summary): return summary
        case .empty: return "No upcoming timed events in the next 8 hours."
        case .denied: return "Calendar access is off. Allow Calendar in Android app permissions."
        case .unavailable: return "Calendar data is unavailable."
        }
    }

    public var nodeResponse: [String: String] {
        switch self {
        case .denied: return ["error": message, "code": "PERMISSION_DENIED"]
        case .unavailable: return ["error": message, "code": "UNAVAILABLE"]
        default: return ["summary": message]
        }
    }
}
