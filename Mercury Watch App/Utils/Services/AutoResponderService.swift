//
//  AutoResponderService.swift
//  Mercury Watch App
//
//  Created on 14/03/26.
//

import Foundation
import TDLibKit
import Intents
import CoreMotion
import EventKit
import UserNotifications
#if os(watchOS)
import WatchKit
#else
import UIKit
#endif

/// Lets the agent interrupt the user with appropriate urgency: a critical
/// alert bypasses silent mode / Focus (requires the critical-alerts
/// entitlement); otherwise it lands as a time-sensitive notification.
enum AgentAlertService {

    private static let logger = LoggerService(String(describing: AgentAlertService.self))

    static func raise(_ text: String, critical: Bool = true) {
        let content = UNMutableNotificationContent()
        content.title = "Agent"
        content.body = text
        if #available(iOS 15.0, watchOS 8.0, *) {
            content.interruptionLevel = critical ? .critical : .timeSensitive
        }
        content.sound = critical ? .defaultCritical : .default
        let request = UNNotificationRequest(
            identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            if let error { logger.log("Agent alert failed: \(error)", level: .error) }
        }
    }
}

/// Actuator layer: lets the agent make the device *do* things, not just
/// report. Cross-platform; URL opening is bridged per platform.
enum SystemActionService {

    private static let logger = LoggerService(String(describing: SystemActionService.self))
    private static let callProtocol = CallProtocol(
        libraryVersions: ["4.0.0"], maxLayer: 92, minLayer: 65,
        udpP2p: true, udpReflector: true)

    @MainActor static func open(_ url: URL) {
        #if os(watchOS)
        WKApplication.shared().openSystemURL(url)
        #else
        UIApplication.shared.open(url)
        #endif
    }

    static func navigate(to place: String) async -> String {
        let q = place.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? place
        guard let url = URL(string: "https://maps.apple.com/?q=\(q)") else { return "Invalid place" }
        await open(url)
        return "Opening directions to \(place)"
    }

    static func play(query: String) async -> String {
        // Resolve to an Apple Music URL then open it
        guard let link = await StatusDataService.lookupSongLink(query: query) else {
            return "Couldn't find \"\(query)\""
        }
        if let line = link.split(separator: "\n").first(where: { $0.hasPrefix("http") }),
           let url = URL(string: String(line)) {
            await open(url)
            return "Now playing \(query)"
        }
        return link
    }

    static func addReminder(_ text: String) async -> String {
        #if os(watchOS)
        // EKEventStore.save is unavailable on watchOS
        return "Reminders can only be created from iPhone"
        #else
        let store = EKEventStore()
        do {
            guard try await store.requestFullAccessToReminders() else {
                return "Reminders access denied"
            }
            let reminder = EKReminder(eventStore: store)
            reminder.title = text
            reminder.calendar = store.defaultCalendarForNewReminders()
            try store.save(reminder, commit: true)
            return "Reminder set: \(text)"
        } catch {
            logger.log(error, level: .error)
            return "Couldn't set reminder"
        }
        #endif
    }

    static func call(userName: String) async -> String {
        do {
            guard let users = try await TDLibManager.shared.client?.searchContacts(
                    limit: 1, query: userName),
                  let userId = users.userIds.first else {
                return "Contact \"\(userName)\" not found"
            }
            _ = try await TDLibManager.shared.client?.createCall(
                isVideo: false, protocol: callProtocol, userId: userId)
            return "Calling \(userName)…"
        } catch {
            logger.log(error, level: .error)
            return "Couldn't start the call"
        }
    }
}

class AutoResponderService: TDLibManagerProtocol {

    private let logger = LoggerService(AutoResponderService.self)
    private let motionManager = CMMotionActivityManager()
    private var isAutomotive: Bool = false
    private var isWorkoutActive: Bool = false

    init() {
        startActivityMonitoring()
        TDLibManager.shared.subscribe(self)
    }

    deinit {
        TDLibManager.shared.unsubscribe(self)
    }

    /// Tracks chats we've already DND-replied to this session to avoid spam
    private var dndRepliedChats: Set<Int64> = []

    func updateHandler(update: Update) {
        guard case .updateNewMessage(let msg) = update else { return }
        let message = msg.message
        guard !message.isOutgoing else { return }

        let chatId = message.chatId

        // Focus auto-reply: respond to ALL chats when Focus is active
        if AutoResponderStore.isFocusAutoReplyEnabled,
           !AutoResponderStore.isAssistantChat(chatId),
           INFocusStatusCenter.default.focusStatus.isFocused == true,
           !dndRepliedChats.contains(chatId) {

            dndRepliedChats.insert(chatId)
            let profile = AutoResponderStore.autoDetectProfile(
                isAutomotive: isAutomotive,
                isWorkout: isWorkoutActive
            )
            var reply = profile.message

            Task {
                // Only auto-reply in one-on-one chats: replies can carry
                // location/health/calendar context that must not leak into
                // groups, channels, or bot chats
                let chat = try? await TDLibManager.shared.client?.getChat(chatId: chatId)
                guard case .chatTypePrivate = chat?.type else { return }

                var context: [String] = []

                // Profile-specific enhanced context (honouring per-category consent)
                switch profile.id {
                case "sleep":
                    if AutoResponderStore.isConsented(.health),
                       let sleepCtx = await StatusDataService.buildSleepContextStatus() {
                        context.append(sleepCtx)
                    }
                case "driving":
                    if AutoResponderStore.isConsented(.location),
                       AutoResponderStore.isConsented(.calendar),
                       let driveCtx = await StatusDataService.buildDrivingContextStatus() {
                        context.append(driveCtx)
                    }
                case "work":
                    if AutoResponderStore.isConsented(.calendar),
                       let availability = await StatusDataService.buildWorkAvailabilityStatus() {
                        context.append(availability)
                    }
                case "workout":
                    if AutoResponderStore.isConsented(.health),
                       let workoutCtx = await StatusDataService.buildWorkoutContextStatus() {
                        context.append(workoutCtx)
                    }
                default:
                    break
                }

                // Generic context from profile toggles (honouring per-category consent)
                if profile.includeCalendar, profile.id != "work",
                   AutoResponderStore.isConsented(.calendar),
                   let cal = await StatusDataService.buildCalendarStatus() {
                    context.append(cal)
                }
                if profile.includeWorkout, profile.id != "workout",
                   AutoResponderStore.isConsented(.health),
                   let workout = await StatusDataService.buildWorkoutStatus() {
                    context.append(workout)
                }
                if profile.includeHealth,
                   AutoResponderStore.isConsented(.health),
                   let health = await StatusDataService.buildHealthStatus() {
                    context.append(health)
                }
                if profile.includeLocation, profile.id != "driving",
                   AutoResponderStore.isConsented(.location),
                   let loc = await StatusDataService.buildLocationStatus() {
                    context.append(loc)
                }
                if profile.includeBattery,
                   let bat = StatusDataService.buildBatteryStatus() {
                    context.append(bat)
                }
                if !context.isEmpty {
                    reply += "\n" + context.joined(separator: "\n")
                }
                SendMessageService.sendQuickReply(text: reply, chatId: chatId)
                self.logger.log("Focus auto-replied [\(profile.name)] to chat \(chatId)")
            }
            return
        }

        // Reset DND tracking when Focus turns off
        if INFocusStatusCenter.default.focusStatus.isFocused != true {
            dndRepliedChats.removeAll()
        }

        // AI assistant auto-reply for designated chats
        guard AutoResponderStore.isAssistantChat(chatId) else { return }

        guard case .messageText(let textContent) = message.content else { return }
        var rawText = textContent.text.text

        // Trust layer: if a shared secret is set, commands must carry it as
        // "#<token> <command>"; strip it (rewriting to a leading '#') or ignore.
        if let token = AutoResponderStore.token, !token.isEmpty {
            let prefix = "#\(token) "
            guard rawText.hasPrefix(prefix) else { return }
            rawText = "#" + rawText.dropFirst(prefix.count)
        }

        let text = rawText.lowercased().trimmingCharacters(in: .whitespaces)

        // Check for silent tags — suppress notification and auto-respond.
        // Non-tagged messages only auto-respond when natural-language mode is
        // explicitly enabled, preventing accidental loops on normal AI replies.
        let isSilent = text.hasPrefix("#")
        guard isSilent || AutoResponderStore.isNaturalLanguageEnabled else { return }
        if isSilent {
            suppressNotification(messageId: message.id, chatId: chatId)
        }

        // Apply the same limits and audit trail to tagged and natural-language queries.
        guard AutoResponderStore.allowRequest() else {
            SendMessageService.sendQuickReply(text: "Rate limit reached, try again shortly", chatId: chatId)
            return
        }
        AutoResponderStore.audit(command: text, chatId: chatId)
        if isSilent, let denial = AutoResponderStore.consentDenial(for: text) {
            SendMessageService.sendQuickReply(text: denial, chatId: chatId)
            return
        }

        Task {
            let response: String?

            // Handle tagged commands
            if text == "#json" {
                response = await StatusDataService.buildJSONStatus()
            } else if text == "#capabilities" || text == "#caps" {
                response = StatusDataService.buildCapabilities()
            } else if text == "#session" || text == "#whoami" {
                response = "session: \(AutoResponderStore.sessionId)"
            } else if text == "#status" || text == "#full" || text == "#dump" {
                response = await buildFullStatus()
            } else if text == "#health" {
                response = await StatusDataService.buildHealthStatus()
            } else if text == "#location" || text == "#loc" {
                response = await StatusDataService.buildLocationStatus()
            } else if text == "#weather" {
                response = await StatusDataService.buildWeatherStatus()
            } else if text == "#calendar" || text == "#cal" {
                // `??` autoclosures cannot await; fall back explicitly
                if let availability = await StatusDataService.buildWorkAvailabilityStatus() {
                    response = availability
                } else {
                    response = await StatusDataService.buildCalendarStatus()
                }
            } else if text == "#workout" {
                if let workoutContext = await StatusDataService.buildWorkoutContextStatus() {
                    response = workoutContext
                } else {
                    response = await StatusDataService.buildWorkoutStatus()
                }
            } else if text == "#sleep" {
                if let sleepContext = await StatusDataService.buildSleepContextStatus() {
                    response = sleepContext
                } else {
                    response = await StatusDataService.buildSleepStatus()
                }
            } else if text == "#heart" || text == "#hr" || text == "#heartrate" {
                if let hr = await StatusDataService.getCurrentHeartRate() {
                    response = "Heart rate: \(hr) bpm"
                } else { response = nil }
            } else if text == "#steps" {
                if let steps = await StatusDataService.getTodaySteps() {
                    response = "Steps today: \(steps.formatted())"
                } else { response = nil }
            } else if text == "#battery" || text == "#bat" {
                response = StatusDataService.buildBatteryStatus()
            } else if text == "#music" || text == "#playing" {
                response = await StatusDataService.buildNowPlayingWithLink()
            } else if text.hasPrefix("#music ") {
                // Bot sent a song recommendation — look it up
                let searchTerm = String(rawText.dropFirst(7)).trimmingCharacters(in: .whitespaces)
                response = await StatusDataService.lookupSongLink(query: searchTerm)
            } else if text.hasPrefix("#play ") {
                let searchTerm = String(rawText.dropFirst(6)).trimmingCharacters(in: .whitespaces)
                response = await SystemActionService.play(query: searchTerm)
            } else if text.hasPrefix("#navigate ") || text.hasPrefix("#directions ") {
                let place = String(rawText.drop(while: { $0 != " " })).trimmingCharacters(in: .whitespaces)
                response = await SystemActionService.navigate(to: place)
            } else if text.hasPrefix("#remind ") {
                let what = String(rawText.dropFirst(8)).trimmingCharacters(in: .whitespaces)
                response = await SystemActionService.addReminder(what)
            } else if text.hasPrefix("#call ") {
                let who = String(rawText.dropFirst(6)).trimmingCharacters(in: .whitespaces)
                response = await SystemActionService.call(userName: who)
            } else if text.hasPrefix("#open ") {
                let raw = String(rawText.dropFirst(6)).trimmingCharacters(in: .whitespaces)
                if let url = AutoResponderStore.allowedOpenURL(raw) {
                    await SystemActionService.open(url)
                    response = "Opening \(url.absoluteString)"
                } else { response = "Only http:// and https:// URLs are allowed" }
            } else if text.hasPrefix("#alert ") {
                let msg = String(rawText.dropFirst(7)).trimmingCharacters(in: .whitespaces)
                AgentAlertService.raise(msg, critical: true)
                response = nil
            } else if text.hasPrefix("#notify ") {
                let msg = String(rawText.dropFirst(8)).trimmingCharacters(in: .whitespaces)
                AgentAlertService.raise(msg, critical: false)
                response = nil
            } else if text == "#rings" || text == "#activity" {
                response = await StatusDataService.buildActivityRingsStatus()
            } else if text == "#o2" || text == "#oxygen" {
                response = await StatusDataService.buildBloodOxygenStatus()
            } else if text == "#focus" || text == "#dnd" {
                response = StatusDataService.buildFocusStatus() ?? "Focus mode is not active"
            } else if text == "#noise" {
                response = await StatusDataService.buildNoiseLevelStatus()
            } else if text == "#temp" {
                response = await StatusDataService.buildWristTemperatureStatus()
            } else if text == "#vo2" {
                response = await StatusDataService.buildVO2MaxStatus()
            } else if text == "#distance" || text == "#dist" {
                response = await StatusDataService.buildDistanceStatus()
            } else if text == "#speed" {
                response = await StatusDataService.buildWalkingSpeedStatus()
            } else if text == "#respiratory" || text == "#breathing" {
                response = await StatusDataService.buildRespiratoryRateStatus()
            } else if text == "#reminder" || text == "#reminders" {
                response = await StatusDataService.buildRemindersStatus()
            } else if text == "#altitude" || text == "#alt" {
                response = await StatusDataService.buildAltitudeStatus()
            } else if text == "#help" {
                response = """
                Available commands:
                Read / status:
                #status — Full status dump
                #json — Parseable JSON snapshot
                #capabilities — Device capabilities & commands
                #session — Stable device session id
                #health — Steps, calories, heart rate
                #heart — Heart rate
                #steps — Step count
                #rings — Activity rings
                #o2 — Blood oxygen
                #sleep — Sleep data
                #workout — Workout status
                #calendar — Calendar/availability
                #location — Current location
                #weather — Weather conditions
                #music — Now playing (or #music <song>)
                #battery — Battery level
                #focus — Focus mode status
                #noise — Ambient noise
                #temp — Wrist temperature
                #vo2 — VO2 Max
                #speed — Walking speed
                #distance — Distance today
                #respiratory — Respiratory rate
                #reminder — Next reminder
                #altitude — Altitude
                Actions & alerts:
                #navigate <place> — Open Maps directions
                #play <song> — Open song in Apple Music
                #remind <text> — Create a reminder (iPhone)
                #call <name> — Start a Telegram call
                #open <https://url> — Open a web link
                #alert <text> — Critical notification
                #notify <text> — Time-sensitive notification
                """
            } else if text.hasPrefix("#") {
                // Unknown tag — ignore silently
                response = nil
            } else {
                // Natural language query
                response = await matchAndFetch(text)
            }

            if let response {
                SendMessageService.sendQuickReply(text: response, chatId: chatId)
                logger.log("Auto-responded\(isSilent ? " (silent)" : "") to assistant chat \(chatId)")
            }
        }
    }

    func connectionStateUpdate(state: ConnectionState) {}
    func authorizationStateUpdate(state: AuthorizationState) {}

    private func suppressNotification(messageId: Int64, chatId: Int64) {
        // Mark message as read immediately to suppress notification
        Task {
            do {
                try await TDLibManager.shared.client?.openChat(chatId: chatId)
                try await TDLibManager.shared.client?.viewMessages(
                    chatId: chatId,
                    forceRead: true,
                    messageIds: [messageId],
                    source: nil
                )
                try await TDLibManager.shared.client?.closeChat(chatId: chatId)
            } catch {
                logger.log(error, level: .error)
            }
        }
    }

    private func startActivityMonitoring() {
        guard CMMotionActivityManager.isActivityAvailable() else { return }
        motionManager.startActivityUpdates(to: .main) { [weak self] activity in
            guard let activity else { return }
            self?.isAutomotive = activity.automotive
            self?.isWorkoutActive = activity.running || activity.cycling
        }
    }

    // MARK: - Query Matching

    private func matchAndFetch(_ text: String) async -> String? {
        // Match multiple queries and combine responses
        var responses: [String] = []

        func matches(_ text: String, keywords: [String], requiring categories: Set<AutoResponderStore.Consent>) -> Bool {
            guard keywords.contains(where: { text.contains($0) }) else { return false }
            if let denial = AutoResponderStore.consentDenial(requiring: categories) {
                if !responses.contains(denial) { responses.append(denial) }
                return false
            }
            return true
        }

        if matches(text, keywords: ["heart rate", "heart", "bpm", "pulse"], requiring: [.health]) {
            if let hr = await StatusDataService.getCurrentHeartRate() {
                responses.append("Heart rate: \(hr) bpm")
            }
        }

        if matches(text, keywords: ["steps", "step count", "walking"], requiring: [.health]) {
            if let steps = await StatusDataService.getTodaySteps() {
                responses.append("Steps today: \(steps.formatted())")
            }
        }

        if matches(text, keywords: ["calories", "energy", "active energy"], requiring: [.health]) {
            if let cal = await StatusDataService.getActiveCalories() {
                responses.append("Active calories: \(cal) cal")
            }
        }

        if matches(text, keywords: ["location", "where are you", "where r u", "position", "gps"], requiring: [.location]) {
            if let loc = await StatusDataService.buildLocationStatus() {
                responses.append(loc)
            }
        }

        if matches(text, keywords: ["weather", "temperature", "forecast", "outside"], requiring: [.location]) {
            if let weather = await StatusDataService.buildWeatherStatus() {
                responses.append(weather)
            }
        }

        if matches(text, keywords: ["workout", "exercise", "training", "running", "gym"], requiring: [.health]) {
            if let workout = await StatusDataService.buildWorkoutStatus() {
                responses.append(workout)
            }
        }

        if matches(text, keywords: ["busy", "calendar", "schedule", "meeting"], requiring: [.calendar]) {
            if let cal = await StatusDataService.buildCalendarStatus() {
                responses.append(cal)
            }
        }

        if matches(text, keywords: ["sleep", "slept", "rest", "how did you sleep", "when did you go to bed", "bedtime"], requiring: [.health]) {
            if let sleep = await StatusDataService.buildSleepStatus() {
                responses.append(sleep)
            } else if let sleepCtx = await StatusDataService.buildSleepContextStatus() {
                responses.append(sleepCtx)
            }
        }

        if matches(text, keywords: ["activity", "rings", "move ring", "stand"], requiring: [.health]) {
            if let rings = await StatusDataService.buildActivityRingsStatus() {
                responses.append(rings)
            }
        }

        if matches(text, keywords: ["oxygen", "spo2", "blood oxygen", "o2"], requiring: [.health]) {
            if let spo2 = await StatusDataService.buildBloodOxygenStatus() {
                responses.append(spo2)
            }
        }

        if matches(text, keywords: ["noise", "loud", "sound", "decibel", "db"], requiring: [.health]) {
            if let noise = await StatusDataService.buildNoiseLevelStatus() {
                responses.append(noise)
            }
        }

        if matches(text, keywords: ["altitude", "elevation", "height"], requiring: [.location]) {
            if let alt = await StatusDataService.buildAltitudeStatus() {
                responses.append(alt)
            }
        }

        if matches(text, keywords: ["listening", "music", "playing", "song", "what are you listening"], requiring: [.media]) {
            if let np = await StatusDataService.buildNowPlayingWithLink() {
                responses.append(np)
            }
        }

        if matches(text, keywords: ["battery", "charge", "power"], requiring: []) {
            if let bat = StatusDataService.buildBatteryStatus() {
                responses.append(bat)
            }
        }

        if matches(text, keywords: ["reminder", "task", "todo", "to do", "to-do"], requiring: [.calendar]) {
            if let rem = await StatusDataService.buildRemindersStatus() {
                responses.append(rem)
            }
        }

        if matches(text, keywords: ["wrist temp", "body temp", "wrist temperature"], requiring: [.health]) {
            if let temp = await StatusDataService.buildWristTemperatureStatus() {
                responses.append(temp)
            }
        }

        if matches(text, keywords: ["vo2", "vo2 max", "cardio fitness", "fitness level"], requiring: [.health]) {
            if let vo2 = await StatusDataService.buildVO2MaxStatus() {
                responses.append(vo2)
            }
        }

        if matches(text, keywords: ["breathing", "respiratory", "breath rate", "respiration"], requiring: [.health]) {
            if let resp = await StatusDataService.buildRespiratoryRateStatus() {
                responses.append(resp)
            }
        }

        if matches(text, keywords: ["walking speed", "pace", "how fast"], requiring: [.health]) {
            if let speed = await StatusDataService.buildWalkingSpeedStatus() {
                responses.append(speed)
            }
        }

        if matches(text, keywords: ["distance", "how far", "miles", "km"], requiring: [.health]) {
            if let dist = await StatusDataService.buildDistanceStatus() {
                responses.append(dist)
            }
        }

        if matches(text, keywords: ["focus", "do not disturb", "dnd", "focus mode"], requiring: []) {
            if let focus = StatusDataService.buildFocusStatus() {
                responses.append(focus)
            }
        }

        if matches(text, keywords: ["health", "vitals", "health status", "how are you", "status", "check in"], requiring: [.health]) {
            if let health = await StatusDataService.buildHealthStatus() {
                responses.append(health)
            }
        }

        if matches(text, keywords: ["available", "free", "when can you", "when will you", "availability", "when are you free"], requiring: [.calendar]) {
            if let avail = await StatusDataService.buildWorkAvailabilityStatus() {
                responses.append(avail)
            } else {
                responses.append("No meetings on my calendar — I'm free")
            }
        }

        if matches(text, keywords: ["driving", "commute", "eta", "how long", "when will you arrive", "where are you heading"], requiring: [.location, .calendar]) {
            if let drive = await StatusDataService.buildDrivingContextStatus() {
                responses.append(drive)
            }
        }

        if matches(text, keywords: ["workout detail", "how long have you been", "when did you start", "exercise detail"], requiring: [.health]) {
            if let workoutCtx = await StatusDataService.buildWorkoutContextStatus() {
                responses.append(workoutCtx)
            }
        }

        // "Give me everything" / "full status" returns all available data
        if matches(text, keywords: ["full status", "all data", "everything", "full report", "all sensors", "all stats"], requiring: []) {
            return await buildFullStatus()
        }

        guard !responses.isEmpty else { return nil }
        return responses.joined(separator: "\n")
    }

    private func buildFullStatus() async -> String? {
        if let denial = AutoResponderStore.consentDenial(for: "#status") { return denial }
        var sections: [String] = []

        // Lead with the Focus profile summary (human-readable)
        let profile = AutoResponderStore.autoDetectProfile(
            isAutomotive: isAutomotive,
            isWorkout: isWorkoutActive
        )
        var summary = "[\(profile.name.uppercased())] \(profile.message)"

        // Add the profile-specific rich context
        var profileContext: [String] = []
        switch profile.id {
        case "sleep":
            if let ctx = await StatusDataService.buildSleepContextStatus() { profileContext.append(ctx) }
        case "driving":
            if let ctx = await StatusDataService.buildDrivingContextStatus() { profileContext.append(ctx) }
        case "work":
            if let ctx = await StatusDataService.buildWorkAvailabilityStatus() { profileContext.append(ctx) }
        case "workout":
            if let ctx = await StatusDataService.buildWorkoutContextStatus() { profileContext.append(ctx) }
        default:
            break
        }
        if !profileContext.isEmpty {
            summary += "\n" + profileContext.joined(separator: "\n")
        }
        sections.append(summary)

        // Separator
        sections.append("---")

        // Full data dump
        var data: [String] = []
        if let health = await StatusDataService.buildHealthStatus() { data.append(health) }
        if let rings = await StatusDataService.buildActivityRingsStatus() { data.append(rings) }
        if let spo2 = await StatusDataService.buildBloodOxygenStatus() { data.append(spo2) }
        if let cal = await StatusDataService.buildCalendarStatus() { data.append(cal) }
        if let avail = await StatusDataService.buildWorkAvailabilityStatus() { data.append(avail) }
        if let rem = await StatusDataService.buildRemindersStatus() { data.append(rem) }
        if let loc = await StatusDataService.buildLocationStatus() { data.append(loc) }
        if let weather = await StatusDataService.buildWeatherStatus() { data.append(weather) }
        if let np = StatusDataService.buildNowPlayingStatus() { data.append(np) }
        if let noise = await StatusDataService.buildNoiseLevelStatus() { data.append(noise) }
        if let alt = await StatusDataService.buildAltitudeStatus() { data.append(alt) }
        if let temp = await StatusDataService.buildWristTemperatureStatus() { data.append(temp) }
        if let vo2 = await StatusDataService.buildVO2MaxStatus() { data.append(vo2) }
        if let resp = await StatusDataService.buildRespiratoryRateStatus() { data.append(resp) }
        if let speed = await StatusDataService.buildWalkingSpeedStatus() { data.append(speed) }
        if let dist = await StatusDataService.buildDistanceStatus() { data.append(dist) }
        if let focus = StatusDataService.buildFocusStatus() { data.append(focus) }
        if let bat = StatusDataService.buildBatteryStatus() { data.append(bat) }

        if !data.isEmpty {
            sections.append(data.joined(separator: "\n"))
        }

        return sections.joined(separator: "\n")
    }
}
