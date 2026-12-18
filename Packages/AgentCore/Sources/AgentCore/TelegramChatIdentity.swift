import Foundation

/// Presentation only. Telegram chat IDs remain the source of truth for navigation.
public struct TelegramChatIdentity: Hashable, Sendable {
    public let title: String
    public let filterReason: String?
    public let canMatchByTitle: Bool

    public init(
        chatID: Int64, title: String, firstName: String? = nil, lastName: String? = nil,
        username: String? = nil, deleted: Bool = false, scam: Bool = false,
        fake: Bool = false, blocked: Bool = false
    ) {
        // An empty name, a failed lookup or the ability to report spam proves nothing.
        if deleted { filterReason = "Deleted account" }
        else if scam { filterReason = "Marked as scam by Telegram" }
        else if fake { filterReason = "Marked as fake by Telegram" }
        else if blocked { filterReason = "Blocked" }
        else { filterReason = nil }

        let original = Self.visibleText(title)
        canMatchByTitle = original != nil && filterReason == nil
        let name = [firstName, lastName].compactMap(Self.visibleText).joined(separator: " ")
        let handle = Self.visibleText(username).map { $0.hasPrefix("@") ? $0 : "@" + $0 }
        self.title = original ?? (name.isEmpty ? nil : name) ?? handle
            ?? "Unnamed chat · \(String(chatID.magnitude).suffix(6))"
    }

    /// Preserve meaningful graphemes (including joined emoji and accents) intact.
    private static func visibleText(_ text: String?) -> String? {
        guard let text else { return nil }
        func invisible(_ character: Character) -> Bool {
            character.unicodeScalars.allSatisfy { scalar in
                if scalar.properties.isWhitespace || scalar.properties.isDefaultIgnorableCodePoint
                    || scalar.value == 0x2800 { return true } // Braille pattern blank
                switch scalar.properties.generalCategory {
                case .control, .format, .nonspacingMark, .enclosingMark: return true
                default: return false
                }
            }
        }
        guard let start = text.firstIndex(where: { !invisible($0) }),
              let end = text.lastIndex(where: { !invisible($0) }) else { return nil }
        return text[start...end].split(whereSeparator: \.isNewline).joined(separator: " ")
    }
}
