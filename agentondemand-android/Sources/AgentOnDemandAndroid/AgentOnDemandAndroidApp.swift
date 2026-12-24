import Foundation
import AgentCore
import SkipFuse
import SwiftUI

let logger: Logger = Logger(subsystem: "com.doctordurant.agentondemand.android", category: "AgentOnDemandAndroid")

/* SKIP @bridge */public struct AgentOnDemandAndroidRootView: View {
    /* SKIP @bridge */public init() {}

    public var body: some View {
        ContentView()
    }
}

/* SKIP @bridge */public final class AgentOnDemandAndroidAppDelegate: Sendable {
    /* SKIP @bridge */public static let shared = AgentOnDemandAndroidAppDelegate()

    private init() {}

    /* SKIP @bridge */public func onInit() {
        logger.debug("AgentOnDemand Android onInit")
    }

    /* SKIP @bridge */public func onLaunch() {
        logger.debug("AgentOnDemand Android onLaunch")
        Task { @MainActor in
            AppViewModel.shared.startTelegram()
            if AppViewModel.shared.isAutoConnect,
               (!AppViewModel.shared.gatewayURL.isEmpty || !AppViewModel.shared.remoteURL.isEmpty) {
                AppViewModel.shared.startNode()
            }
        }
    }

    /* SKIP @bridge */public func reviewSharedText(_ text: String) {
        Task { @MainActor in
            let model = AppViewModel.shared
            guard !model.isWatch else { return }
            model.pendingChat = nil
            model.pendingShares.append(text)
            model.selectedTab = "chats"
        }
    }

    /* SKIP @bridge */public func openDestination(_ destination: String) {
        Task { @MainActor in
            let model = AppViewModel.shared
            if destination == "voice" {
                model.selectedTab = "voice"
            } else if let chat = Int64(destination) {
                model.selectedTab = "chats"
                model.pendingChat = chat
                model.routeToChat()
            }
        }
    }

    /* SKIP @bridge */public func onResume() {
        logger.debug("AgentOnDemand Android onResume")
        Task { @MainActor in
            AppViewModel.shared.actionReview.foreground = true
            AppViewModel.shared.resumePhoneChat()
            if AppViewModel.shared.isAutoConnect,
               (AppViewModel.shared.nodeStatus == .idle || AppViewModel.shared.nodeStatus == .error),
               (!AppViewModel.shared.gatewayURL.isEmpty || !AppViewModel.shared.remoteURL.isEmpty) {
                AppViewModel.shared.startNode()
            }
        }
    }

    /* SKIP @bridge */public func onPause() {
        logger.debug("AgentOnDemand Android onPause")
        Task { @MainActor in
            AppViewModel.shared.actionReview.foreground = false
            AppViewModel.shared.finishNote(send: false)
            PlatformTelegram.stopPlaying()
            if AppViewModel.shared.inputMode == .held { AppViewModel.shared.stopVoice() }
        }
    }

    /* SKIP @bridge */public func onStop() {
        logger.debug("AgentOnDemand Android onStop")
        Task { @MainActor in AppViewModel.shared.suspendPhoneChat() }
    }

    /* SKIP @bridge */public func onDestroy() {
        logger.debug("AgentOnDemand Android onDestroy")
        Task { @MainActor in
            AppViewModel.shared.stopVoice()
            AppViewModel.shared.stopNode(disableAutoConnect: false)
        }
    }

    /* SKIP @bridge */public func onLowMemory() {
        logger.debug("AgentOnDemand Android onLowMemory")
    }
}
