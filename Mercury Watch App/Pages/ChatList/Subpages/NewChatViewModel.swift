//
//  NewChatViewModel.swift
//  Mercury Watch App
//
//  Created on 14/03/26.
//

import Foundation
import TDLibKit

@Observable
class NewChatViewModel {

    var contacts: [ContactItem] = []
    var isLoading: Bool = true
    var searchQuery: String = ""
    var creating = false
    var failed = false

    private let logger = LoggerService(NewChatViewModel.self)

    struct ContactItem: Identifiable {
        let id: Int64
        let name: String
        let avatar: AvatarModel
        let statusText: String
    }

    func loadContacts(secret: Bool) {
        isLoading = true
        Task.detached(priority: .high) {
            do {
                guard let result = try await TDLibManager.shared.client?.searchContacts(
                    limit: 200,
                    query: ""
                ) else { return }

                let me = try await TDLibManager.shared.client?.getMe()
                var items: [ContactItem] = []
                for userId in result.userIds {
                    guard let user = try await TDLibManager.shared.client?.getUser(userId: userId)
                    else { continue }

                    if secret {
                        guard let me, me.id != user.id, case .userTypeRegular = user.type else { continue }
                    }
                    items.append(ContactItem(
                        id: user.id,
                        name: user.fullName,
                        avatar: user.toAvatarModel(),
                        statusText: user.statusDescription
                    ))
                }

                items.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

                await MainActor.run {
                    self.contacts = items
                    self.isLoading = false
                }
            } catch {
                self.logger.log(error, level: .error)
                await MainActor.run { self.isLoading = false }
            }
        }
    }

    var filteredContacts: [ContactItem] {
        if searchQuery.isEmpty { return contacts }
        return contacts.filter {
            $0.name.localizedCaseInsensitiveContains(searchQuery)
        }
    }

    func openChat(with contact: ContactItem, secret: Bool = false, completion: @escaping (Int64) -> Void) {
        guard !creating else { return }
        creating = true
        Task { @MainActor in
            defer { creating = false }
            do {
                let chatId: Int64?

                if secret {
                    let secretChat = try await TDLibManager.shared.client?.createNewSecretChat(
                        userId: contact.id
                    )
                    chatId = secretChat?.isSecretConversation == true ? secretChat?.id : nil
                } else {
                    let chat = try await TDLibManager.shared.client?.createPrivateChat(
                        force: false,
                        userId: contact.id
                    )
                    chatId = chat?.id
                }

                guard let chatId else { failed = true; return }

                await MainActor.run {
                    completion(chatId)
                }
            } catch {
                failed = true
            }
        }
    }
}
