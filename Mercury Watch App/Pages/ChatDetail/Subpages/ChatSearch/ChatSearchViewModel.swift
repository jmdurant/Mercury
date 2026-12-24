import Foundation
import TDLibKit
import AgentCore

extension TelegramSearch {
    static func apple(chat: Int64, secret: Bool) -> TelegramSearch {
        TelegramSearch(chat: chat) { chat, query, cursor in
            guard let client = TDLibManager.shared.client else { throw CancellationError() }
            let batch: [Message]
            let next: String
            #if os(watchOS)
            // The Watch runs without TDLib's message database. Scan one bounded page per request.
            let page = await TelegramHistory.messages(chat: chat, before: Int64(cursor) ?? 0, limit: 60)
            if page.failed && page.rows.isEmpty { throw CancellationError() }
            batch = Array(page.rows.reversed())
            next = page.exhausted ? "" : String(page.cursor)
            #else
            if secret {
                let page = try await client.searchSecretMessages(chatId: chat, filter: nil, limit: 30,
                                                                 offset: cursor, query: query)
                batch = page.messages
                next = page.nextOffset
            } else {
                let page = try await client.searchChatMessages(chatId: chat, filter: nil,
                    fromMessageId: Int64(cursor) ?? 0, limit: 30, offset: 0, query: query, senderId: nil, topicId: nil)
                batch = page.messages
                next = page.nextFromMessageId == 0 ? "" : String(page.nextFromMessageId)
            }
            #endif
            var hits: [Hit] = []
            for message in batch {
                try Task.checkCancellation()
                guard message.chatId == chat, !message.hidesPreview, !message.protectAttachment,
                      !message.containsSpoiler else { continue }
                let text: String
                switch message.content {
                case .messageText(let value): text = value.text.visibleText
                case .messagePhoto(let value): text = value.caption.visibleText
                case .messageVideo(let value): text = value.caption.visibleText
                case .messageAnimation(let value): text = value.caption.visibleText
                case .messageVoiceNote(let value): text = value.caption.visibleText
                case .messageDocument(let value): text = value.caption.containsSpoiler ? "" : value.caption.visibleText
                case .messageAudio(let value): text = value.caption.containsSpoiler ? "" : value.caption.visibleText
                default: continue
                }
                guard !text.isEmpty else { continue }
                #if os(watchOS)
                guard text.localizedCaseInsensitiveContains(query) else { continue }
                #endif
                let sender = message.isOutgoing ? "You" : await message.senderId.username() ?? "Message"
                hits.append(Hit(id: message.id, chat: chat, sender: sender, preview: text, date: message.date))
            }
            guard client === TDLibManager.shared.client else { throw CancellationError() }
            return Page(hits: hits, next: next)
        }
    }
}
