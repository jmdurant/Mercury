import Foundation

/// Telegram may put the localization key and the encrypted chat ID in
/// different parts of an APNs payload. Never inspect or log message bodies.
public enum TelegramPushPrivacy {
    public static func isSecret(_ payload: [AnyHashable: Any]) -> Bool {
        if payload["encryption_id"] != nil || payload["secret_chat_id"] != nil { return true }
        for key in ["loc_key", "loc-key"] {
            if let value = payload[key] as? String,
               ["ENCRYPTED_MESSAGE", "ENCRYPTION_REQUEST", "ENCRYPTION_ACCEPT"].contains(value) {
                return true
            }
        }
        for key in ["aps", "alert", "custom", "data"] {
            if let nested = payload[key] as? [AnyHashable: Any], isSecret(nested) { return true }
        }
        return false
    }
}
