/// The original TDLib position survives filtering of unsupported keyboard actions.
public struct TelegramInlineButton: Hashable, Codable, Sendable {
    public let row: Int
    public let column: Int
    public let label: String
    public let key: String

    public static let quickReplies = ["👍", "On my way", "Thanks!", "Give me a minute", "Call you soon"]
}
