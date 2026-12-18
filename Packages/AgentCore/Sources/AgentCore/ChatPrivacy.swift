import Foundation

/// Telegram's cloud timers count from sending. Secret chats can also use short read timers.
public enum ChatPrivacy {
    public static func timers(secret: Bool) -> [Int] {
        let days = [86400, 604800, 2678400]
        return [0] + (secret ? [5, 10, 30, 60, 3600] : []) + days
    }

    public static func duration(_ seconds: Int) -> String {
        switch seconds {
        case 0: return "Off"
        case 60: return "1 minute"
        case 3600: return "1 hour"
        case 86400: return "1 day"
        case 604800: return "1 week"
        case 2678400: return "1 month"
        case _ where seconds % 86400 == 0: return "\(seconds / 86400) days"
        case _ where seconds % 3600 == 0: return "\(seconds / 3600) hours"
        case _ where seconds % 60 == 0: return "\(seconds / 60) minutes"
        default: return "\(seconds) seconds"
        }
    }

    /// Only the secure origin is safe to hand to another app. Never forward a
    /// gateway path, credentials, draft, chat history, token or pairing grant.
    public static func dashboard(_ gateway: URL?) -> URL? {
        guard let gateway,
              let validated = OpenClawNetworkPolicy.gatewayURL(gateway.absoluteString, remote: true),
              var components = URLComponents(url: validated, resolvingAgainstBaseURL: false) else { return nil }
        components.scheme = "https"
        components.path = "/"
        components.query = nil
        return components.url
    }

    public static let gatewayNotice = "This chat is saved on your gateway. For a separate Incognito chat, open the gateway Control UI and choose New thread → Incognito before typing. History expires after 24 hours or a gateway restart. Providers, tools and logs may keep data."
}
