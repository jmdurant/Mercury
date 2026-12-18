import Foundation
import Observation

/// Only typed actions can reach the platform launcher. A gateway cannot supply
/// arbitrary URL schemes, Android intents or arguments to a local shortcut.
public struct DeviceAction: Equatable, Sendable {
    public enum Mode: String, CaseIterable, Identifiable, Sendable {
        case automatic, ask, disabled
        public var id: String { rawValue }
        public var label: String {
            switch self {
            case .automatic: return "Allow automatically"
            case .ask: return "Ask every time"
            case .disabled: return "Disabled"
            }
        }
    }

    public enum Kind: String, CaseIterable, Identifiable, Sendable {
        case link = "url.open"
        case directions = "maps.navigate"
        case reminder = "reminders.add"
        case shortcut = "shortcuts.run"
        case launchApp = "app.launch"
        case telegramCall = "#call"
        case music = "#play"

        public var id: String { rawValue }
        public var label: String {
            switch self {
            case .link: return "Open web link"
            case .directions: return "Open directions"
            case .reminder: return "Add reminder"
            case .shortcut: return "Run Shortcut"
            case .launchApp: return "Open selected app"
            case .telegramCall: return "Call Telegram contact"
            case .music: return "Open Apple Music"
            }
        }
        public static let common: [Kind] = [.link, .directions]
        public static let iPhone: [Kind] = common + [.reminder, .shortcut]
        public static let android: [Kind] = common + [.reminder, .launchApp]

        public static func telegramCommand(_ text: String) -> Kind? {
            switch text.split(whereSeparator: { $0.isWhitespace }).first?.lowercased() {
            case "#open": return .link
            case "#navigate", "#directions": return .directions
            case "#remind": return .reminder
            case "#call": return .telegramCall
            case "#play": return .music
            default: return nil
            }
        }

        fileprivate var parameter: String {
            switch self {
            case .link: return "url"
            case .directions: return "destination"
            case .reminder: return "title"
            case .shortcut: return "name"
            case .launchApp: return "package"
            case .telegramCall, .music: return "query"
            }
        }
    }

    public let kind: Kind
    public let value: String

    public init(kind: Kind, value raw: String) throws {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.utf8.count <= (kind == .link ? 2048 : 256),
              value.rangeOfCharacter(from: .controlCharacters) == nil,
              !value.contains("\u{2028}"), !value.contains("\u{2029}") else {
            throw ActionFailure.invalid(kind.parameter)
        }
        self.kind = kind
        if kind == .link {
            guard let url = AgentTrustPolicy.allowedOpenURL(value),
                  url.user == nil, url.password == nil, !value.contains("\\") else {
                throw ActionFailure.invalid("url")
            }
            self.value = url.absoluteString
        } else {
            self.value = value
        }
    }

    public init(kind: Kind, parameters: [String: Any]) throws {
        guard parameters.count == 1, let value = parameters[kind.parameter] as? String else {
            throw ActionFailure.invalid(kind.parameter)
        }
        try self.init(kind: kind, value: value)
    }

    public var detail: String {
        switch kind {
        case .link:
            let host = URL(string: value)?.host ?? ""
            return host + "\n\n" + value
        default: return value
        }
    }

    public func launchURL(android: Bool) -> URL? {
        let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        guard let encoded = value.addingPercentEncoding(withAllowedCharacters: safe) else { return nil }
        switch kind {
        case .link: return URL(string: value)
        case .directions:
            let base = android ? "https://www.google.com/maps/dir/?api=1&destination=" : "https://maps.apple.com/directions?destination="
            return URL(string: base + encoded)
        case .shortcut where !android: return URL(string: "shortcuts://run-shortcut?name=" + encoded)
        default: return nil
        }
    }
}

public struct ActionFailure: Error, Equatable, Sendable {
    public let code: String
    public let message: String
    public var result: [String: Any] { ["code": code, "error": message] }
    public init(_ code: String, _ message: String) { self.code = code; self.message = message }
    static func invalid(_ field: String) -> Self {
        Self("INVALID_PARAMS", "Provide only a valid \(field) string.")
    }
    public static let cancelled = Self("USER_DENIED", "Action declined on this device.")
    public static let inactive = Self("FOREGROUND_REQUIRED", "Open AgentOnDemand on the device and try again.")
    public static let expired = Self("APPROVAL_TIMEOUT", "The action request expired.")
    public static let busy = Self("BUSY", "Another action is awaiting approval.")
    public static let disabled = Self("PERMISSION_DENIED", "This request is disabled in App actions.")
    public static let unavailable = Self("UNAVAILABLE", "The device could not open the requested app.")
}

/// The caller first authenticates the gateway or checks the designated Telegram
/// chat and category permissions. Only Ask every time needs a foreground review.
@MainActor @Observable
public final class DeviceActionReview {
    public static let shared = DeviceActionReview()

    public struct Request: Identifiable, Equatable, Sendable {
        public let id = UUID()
        public let action: DeviceAction
        public let source: String
        fileprivate let deadline: TimeInterval
        fileprivate let fromGateway: Bool
    }

    public private(set) var pending: Request?
    public var foreground = false {
        didSet { if !foreground { cancel(.inactive) } }
    }
    public var androidPackage: String {
        didSet {
            save("actionAndroidPackage", androidPackage)
            if oldValue != androidPackage, pending?.action.kind == .launchApp { cancel(.cancelled) }
        }
    }
    public var shortcutName: String {
        didSet {
            save("actionShortcutName", shortcutName)
            if oldValue != shortcutName, pending?.action.kind == .shortcut { cancel(.cancelled) }
        }
    }
    private var modes: [DeviceAction.Kind: DeviceAction.Mode] = [:]
    private let save: (String, String) -> Void
    @ObservationIgnored private var response: CheckedContinuation<ActionFailure?, Never>?
    @ObservationIgnored private var timer: Task<Void, Never>?

    public convenience init(defaults: UserDefaults = .standard) {
        self.init(load: { defaults.string(forKey: $0) }, save: { defaults.set($1, forKey: $0) })
    }

    // Android supplies its SharedPreferences bridge.
    public init(load: (String) -> String?, save: @escaping (String, String) -> Void) {
        self.save = save
        shortcutName = load("actionShortcutName") ?? ""
        androidPackage = load("actionAndroidPackage") ?? ""
        // Preserve choices made in the earlier gateway-only settings screen.
        let legacy = load("gatewayActions")?.split(separator: ",").map(String.init)
        for kind in DeviceAction.Kind.allCases {
            if let saved = load("actionMode." + kind.rawValue) {
                modes[kind] = DeviceAction.Mode(rawValue: saved) ?? .disabled
            } else if let legacy, DeviceAction.Kind.iPhone.contains(kind) {
                modes[kind] = legacy.contains(kind.rawValue) ? .ask : .disabled
            }
        }
    }

    public func mode(for kind: DeviceAction.Kind) -> DeviceAction.Mode {
        modes[kind] ?? .automatic
    }

    public func setMode(_ mode: DeviceAction.Mode, for kind: DeviceAction.Kind) {
        guard mode != self.mode(for: kind) else { return }
        modes[kind] = mode
        save("actionMode." + kind.rawValue, mode.rawValue)
        // Changing to automatic never authorizes an old prompt.
        if pending?.action.kind == kind { cancel(mode == .disabled ? .disabled : .cancelled) }
    }

    private func matchesTarget(_ action: DeviceAction) -> Bool {
        switch action.kind {
        case .shortcut: return action.value == shortcutName.trimmingCharacters(in: .whitespacesAndNewlines)
        case .launchApp: return action.value == androidPackage
        default: return true
        }
    }

    /// Recheck before a side effect if an OS permission dialog or lookup suspended execution.
    public func canPerform(_ action: DeviceAction, under mode: DeviceAction.Mode) -> Bool {
        !Task.isCancelled && mode != .disabled && self.mode(for: action.kind) == mode
            && (mode == .automatic || foreground) && matchesTarget(action)
    }

    @discardableResult
    public func request(_ action: DeviceAction, telegramChat: Int64? = nil,
                        timeoutMs: Int = 25000) async throws -> DeviceAction.Mode {
        let mode = mode(for: action.kind)
        let supported = telegramChat == nil
            ? (DeviceAction.Kind.iPhone.contains(action.kind) || DeviceAction.Kind.android.contains(action.kind))
            : action.kind != .shortcut && action.kind != .launchApp
        guard supported, mode != .disabled, matchesTarget(action) else { throw ActionFailure.disabled }
        guard !Task.isCancelled else { throw ActionFailure.cancelled }
        let wait = min(timeoutMs, 25000)
        guard wait > 0 else { throw ActionFailure.expired }
        if mode == .automatic { return mode }

        guard foreground else { throw ActionFailure.inactive }
        guard pending == nil else { throw ActionFailure.busy }
        let request = Request(action: action, source: telegramChat.map { "Telegram chat \($0)" } ?? "OpenClaw gateway",
                              deadline: ProcessInfo.processInfo.systemUptime + Double(wait) / 1000,
                              fromGateway: telegramChat == nil)
        let failure: ActionFailure? = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                response = continuation
                pending = request
                timer = Task { [weak self] in
                    do { try await Task.sleep(nanoseconds: UInt64(wait) * 1_000_000) }
                    catch { return }
                    self?.resolve(request.id, failure: .expired)
                }
            }
        } onCancel: {
            Task { @MainActor in self.resolve(request.id, failure: .cancelled) }
        }
        if let failure { throw failure }
        guard canPerform(action, under: mode) else { throw ActionFailure.cancelled }
        guard ProcessInfo.processInfo.systemUptime < request.deadline else { throw ActionFailure.expired }
        return mode
    }

    public func answer(_ id: UUID, allow: Bool) { resolve(id, failure: allow ? nil : .cancelled) }

    public func cancelGatewayRequest() {
        if pending?.fromGateway == true { cancel(.cancelled) }
    }

    private func cancel(_ failure: ActionFailure) {
        if let pending { resolve(pending.id, failure: failure) }
    }

    private func resolve(_ id: UUID, failure: ActionFailure?) {
        guard pending?.id == id else { return }
        timer?.cancel()
        timer = nil
        let continuation = response
        response = nil
        pending = nil
        continuation?.resume(returning: failure)
    }
}
