import Foundation
import Observation

@MainActor @Observable
public final class TelegramSearch {
    public struct Hit: Identifiable, Codable, Sendable {
        public let id: Int64
        public let chat: Int64
        public let sender: String
        public let preview: String
        public let date: Int

        public init(id: Int64, chat: Int64, sender: String, preview: String, date: Int) {
            self.id = id
            self.chat = chat
            self.sender = sender
            self.preview = String(preview.prefix(240))
            self.date = date
        }
    }

    public struct Page: Codable, Sendable {
        public let hits: [Hit]
        public let next: String
        public init(hits: [Hit], next: String) {
            self.hits = hits
            self.next = next
        }
    }

    public typealias Fetch = @MainActor (Int64, String, String) async throws -> Page
    public let chat: Int64
    public private(set) var query = ""
    public private(set) var results: [Hit] = []
    public private(set) var loading = false
    public private(set) var failed = false
    public private(set) var hasMore = false
    private var cursor = ""
    private var visited = Set<String>()
    private var invalidated = Set<Int64>()
    private var generation = 0
    @ObservationIgnored private var job: Task<Void, Never>?
    @ObservationIgnored private let fetch: Fetch

    public init(chat: Int64, fetch: @escaping Fetch) {
        self.chat = chat
        self.fetch = fetch
    }

    public func search(_ text: String, debounce: Bool = true) {
        clear()
        query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        load(debounce: debounce)
    }

    public func more() {
        guard !loading, !query.isEmpty, failed || hasMore else { return }
        load(debounce: false)
    }

    /// Discard snapshots that predate edits or removals, even during an in-flight search.
    public func invalidate(_ id: Int64) {
        guard !query.isEmpty else { return }
        invalidated.insert(id)
        results.removeAll { $0.id == id }
    }

    public func clear() {
        generation += 1
        job?.cancel()
        job = nil
        cursor = ""
        visited.removeAll()
        invalidated.removeAll()
        query = ""
        results = []
        failed = false
        loading = false
        hasMore = false
    }

    private func load(debounce: Bool) {
        loading = true
        failed = false
        let request = generation
        job = Task { [weak self, chat, query, cursor, fetch] in
            do {
                if debounce { try await Task.sleep(nanoseconds: 350_000_000) }
                try Task.checkCancellation()
                guard chat != 0 else { throw CancellationError() }
                let page = try await fetch(chat, query, cursor)
                guard let self, self.generation == request else { return }
                self.loading = false
                guard page.hits.allSatisfy({ $0.chat == chat && $0.id != 0 }) else {
                    self.failed = true
                    return
                }
                var ids = Set(self.results.map(\.id))
                self.results += page.hits.filter { !self.invalidated.contains($0.id) && ids.insert($0.id).inserted }
                self.visited.insert(cursor)
                self.cursor = page.next
                self.hasMore = !page.next.isEmpty && !self.visited.contains(page.next)
            } catch {
                guard let self, self.generation == request else { return }
                self.loading = false
                self.failed = true
            }
        }
    }
}
