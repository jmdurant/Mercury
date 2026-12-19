//
//  AppBuildInfo.swift
//  AgentCore
//
//  A version line both apps show in settings, so it is clear which build is
//  installed on the phone and on the watch. `sourceStamp` changes with each
//  behaviour change worth checking on a device; the bundle build number alone
//  may not, since it is often bumped only at upload.
//

import Foundation

public enum AppBuildInfo {
    public static let sourceStamp = "2026-12-19.6 tg-diagnostics-log"

    public static func line(bundle: Bundle = .main) -> String {
        let info = bundle.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "Version \(version) (\(build)) · \(sourceStamp)"
    }
}
