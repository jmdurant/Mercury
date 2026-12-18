//
//  PTTStore.swift
//  Mercury Watch App
//
//  Created on 09/07/26.
//

import Foundation
import Observation

/// The chat menus, status icons and playback service share the same preferences.
@Observable
final class PTTStore {
    @MainActor static let shared = PTTStore()

    private static let chatIdsKey = "pttChatIds"
    private static let autoPlayKey = "pttAutoPlayEnabled"
    private static let liftToSpeakKey = "pttLiftToSpeakEnabled"

    private let defaults: UserDefaults
    private var chatIDs: Set<Int64> {
        didSet { defaults.set(Array(chatIDs), forKey: Self.chatIdsKey) }
    }
    var isAutoPlayEnabled: Bool {
        didSet { defaults.set(isAutoPlayEnabled, forKey: Self.autoPlayKey) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        chatIDs = Set(defaults.array(forKey: Self.chatIdsKey) as? [Int64] ?? [])
        isAutoPlayEnabled = defaults.object(forKey: Self.autoPlayKey) as? Bool ?? true
    }

    /// Keep the chat selection when the Watch master switch is off.
    subscript(chatID: Int64) -> Bool {
        get { chatIDs.contains(chatID) }
        set {
            if newValue { chatIDs.insert(chatID) }
            else { chatIDs.remove(chatID) }
        }
    }

    func shouldAutoPlay(in chatID: Int64) -> Bool {
        isAutoPlayEnabled && self[chatID]
    }

    var chatCount: Int { chatIDs.count }

    func clearAll() { chatIDs.removeAll() }

    static var isLiftToSpeakEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: liftToSpeakKey) }
        set { UserDefaults.standard.set(newValue, forKey: liftToSpeakKey) }
    }
}
