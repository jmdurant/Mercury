import Foundation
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

    /* SKIP @bridge */public func onResume() {
        logger.debug("AgentOnDemand Android onResume")
        Task { @MainActor in
            if AppViewModel.shared.isAutoConnect,
               (AppViewModel.shared.nodeStatus == .idle || AppViewModel.shared.nodeStatus == .error),
               (!AppViewModel.shared.gatewayURL.isEmpty || !AppViewModel.shared.remoteURL.isEmpty) {
                AppViewModel.shared.startNode()
            }
        }
    }

    /* SKIP @bridge */public func onPause() {
        logger.debug("AgentOnDemand Android onPause")
    }

    /* SKIP @bridge */public func onStop() {
        logger.debug("AgentOnDemand Android onStop")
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
