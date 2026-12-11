//
//  MercuryApp.swift
//  Mercury Watch App
//
//  Created by Marco Tammaro on 18/04/24.
//

import SwiftUI
import WidgetKit

@main
struct MercuryApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.isLuminanceReduced) var isLuminanceReduced
    @WKApplicationDelegateAdaptor var appDelegate: AppDelegate
    private let unreadCountBridge = UnreadCountBridge()
    private let autoResponder = AutoResponderService()
    private let pttService = PTTService()

    init() {
        // Respond to the phone's WatchConnectivity sensor requests
        WatchBridge.shared.activate()
    }

    var body: some Scene {
        WindowGroup {

            let isMock = AppState.shared.isMock
            let isAuthenticated = AppState.shared.isAuthenticated

            if isMock || isAuthenticated == true {
                HomePage()
            } else if isAuthenticated == false {
                LoginPage()
            } else {
                ProgressView()
            }

        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active && !isLuminanceReduced {
                OpenClawNodeService.shared.resumeIfEnabled()
            } else if phase == .background {
                OpenClawNodeService.shared.stop(disableAutoConnect: false)
            }
        }
        .onChange(of: isLuminanceReduced) {
            if isLuminanceReduced {
                LoginViewModel.setOfflineStatus()
                OpenClawNodeService.shared.stop(disableAutoConnect: false)
            } else if scenePhase == .active {
                LoginViewModel.setOnlineStatus()
                OpenClawNodeService.shared.resumeIfEnabled()
            }
        }
        .backgroundTask(.appRefresh("mercury.sync")) {
            await BackgroundSyncService.performSync()
        }

    }
}
