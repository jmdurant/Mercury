//
//  PushToTalkAgentIntent.swift
//  ClawWatch (shared: iOS + watchOS)
//
//  One press to arm push-to-talk. On iPhone it joins the PushToTalk channel,
//  which brings up the system hold-to-talk button (Dynamic Island / lock
//  screen) — press and hold to talk, release to stop. Bind this to the
//  iPhone Action Button (Settings → Action Button → Shortcut). The Action
//  Button itself is press-only, so it arms/disarms; the actual hold-to-talk
//  is the system Talk button.
//
//  The Watch shortcut opens the in-app hold button. A shortcut has no
//  release event and must never silently turn on a hands-free microphone.

import AppIntents

struct PushToTalkAgentIntent: AppIntent {
    static var title: LocalizedStringResource = "Push-to-Talk with Agent"
    static var description = IntentDescription(
        "Access push-to-talk with your agent.")
    static var supportedModes: IntentModes = .foreground(.immediate)

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let message = await MainActor.run { () -> String in
            #if os(iOS)
            let ptt = PTTChannelService.shared
            if ptt.isJoined {
                ptt.leave()
                return "Push-to-Talk off."
            }
            if LiveVoiceService.shared.callActive { return "End your active voice session first." }
            let agentId = LiveVoiceService.shared.defaultAgentId
            ptt.join(agentId: agentId, agentName: agentId.isEmpty ? "Agent" : agentId)
            return "Joining Push-to-Talk. Use the system button to talk."
            #else
            LiveVoiceService.shared.showPushToTalk = true
            return "Tap or hold the microphone on your Watch."
            #endif
        }
        return .result(dialog: "\(message)")
    }
}
