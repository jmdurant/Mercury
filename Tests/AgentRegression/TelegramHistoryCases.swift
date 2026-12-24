import Foundation

struct TelegramMessageRow: Identifiable, Decodable {
    var id: Int64
    var chatId: Int64
}

@MainActor enum PlatformTelegram {
    static var requests: [(Int64, Int64, (String) -> Void)] = []
    static var reads: [Int64] = []
    static func loadHistory(chatId: Int64, before: Int64, limit: Int, onResult: @escaping (String) -> Void) {
        requests.append((chatId, before, onResult))
    }
    static func markRead(chatId: Int64, messageId: Int64) { reads.append(messageId) }
    static func openChat(_ chat: Int64) {}
    static func closeChat(_ chat: Int64) {}
    static func stopPlaying() {}
}

@main enum HistoryCases {
    @MainActor static func main() async {
        let model = HistoryModel()
        model.openTelegramChat(22)
        while PlatformTelegram.requests.isEmpty { await Task.yield() }
        let stale = PlatformTelegram.requests.removeFirst()
        model.closeTelegramChat()
        model.openTelegramChat(22)
        while PlatformTelegram.requests.isEmpty { await Task.yield() }
        stale.2(#"[{"id":500,"chatId":22}]"#)
        await Task.yield()
        await model.loadOlderMessages(22)
        precondition(PlatformTelegram.requests.count == 1 && model.historyLoading)
        model.activeChatMessages = [.init(id: 103, chatId: 22)]
        model.deletedMessageIDs.insert(101)
        PlatformTelegram.requests.removeFirst().2(#"[{"id":102,"chatId":22},{"id":101,"chatId":22}]"#)
        while PlatformTelegram.requests.isEmpty { await Task.yield() }
        let second = PlatformTelegram.requests.removeFirst()
        precondition(second.0 == 22 && second.1 == 101)
        second.2("")
        while model.historyLoading { await Task.yield() }
        precondition(model.historyFailed && !model.historyEnded && model.historyCursor == 101)
        precondition(model.activeChatMessages.map(\.id) == [102, 103])
        let retry = Task { await model.loadOlderMessages(22) }
        while PlatformTelegram.requests.isEmpty { await Task.yield() }
        let resumed = PlatformTelegram.requests.removeFirst()
        precondition(resumed.1 == 101)
        resumed.2(#"[{"id":100,"chatId":22}]"#)
        while PlatformTelegram.requests.isEmpty { await Task.yield() }
        PlatformTelegram.requests.removeFirst().2("[]")
        await retry.value
        precondition(model.historyEnded && !model.historyFailed)
        precondition(model.activeChatMessages.map(\.id) == [100, 102, 103])
        precondition(PlatformTelegram.reads == [103])
        print("PASS Telegram history reopening, concurrent reads, live messages, deleted cursor and partial retry")
    }
}
