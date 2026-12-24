import Foundation

/// Match a complete, read-only question. Never treat prose as an action.
public enum AgentReadQuery {
    public static func command(for text: String) -> String? {
        let words = text.lowercased().replacingOccurrences(of: "’", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        switch words {
        case "what's your heart rate", "what is your heart rate", "what's my heart rate",
             "what is my heart rate", "heart rate": return "#heart"
        case "how many steps today", "how many steps have i taken today", "steps today": return "#steps"
        case "how did i sleep", "how long did i sleep", "sleep last night": return "#sleep"
        case "where are you", "where am i", "what's my location": return "#location"
        case "what's my altitude", "what is my altitude", "what is my elevation": return "#altitude"
        case "is do not disturb on", "is dnd on", "is focus mode active": return "#focus"
        case "what's the weather", "how's the weather", "weather today": return "#weather"
        case "what's on my calendar", "what is on my calendar", "what's my next meeting",
             "when am i free", "am i free now", "when is my next meeting": return "#calendar"
        case "what's my next reminder", "what are my reminders": return "#reminders"
        case "what's my battery level", "what is my battery level", "battery level": return "#battery"
        case "what was my last workout", "last workout": return "#workout"
        default: return nil
        }
    }
}
