/// TDLib returns newest first, can return fewer messages than requested,
/// and can include the cursor in the next result. Keep the cursor independent
/// of the rendered list, which may also contain live or deleted messages.
public enum TelegramHistory {
    public struct Page<Row> {
        public let rows: [Row]
        public let cursor: Int64
        public let exhausted: Bool
        public let failed: Bool
    }

    @MainActor
    public static func read<Row>(chat: Int64, before: Int64, limit: Int,
                                 id: KeyPath<Row, Int64>, chatID: KeyPath<Row, Int64>,
                                 fetch: (Int64, Int) async throws -> [Row]) async -> Page<Row> {
        var cursor = before
        var rows = [Row]()
        var seen = Set<Int64>()
        func page(exhausted: Bool = false, failed: Bool = false) -> Page<Row> {
            Page(rows: rows.reversed(), cursor: cursor, exhausted: exhausted, failed: failed)
        }
        // Bound work per tap even when the client serves one cached row per request.
        for _ in 0..<8 {
            do {
                try Task.checkCancellation()
                let batch = try await fetch(cursor, min(100, max(2, limit)))
                guard batch.allSatisfy({ $0[keyPath: chatID] == chat }) else { return page(failed: true) }
                let previous = cursor
                for row in batch {
                    let key = row[keyPath: id]
                    guard key != 0, cursor == 0 || key < cursor, seen.insert(key).inserted else { continue }
                    cursor = key
                    rows.append(row)
                    if rows.count == limit { return page() }
                }
                if cursor == previous { return page(exhausted: true) }
            } catch {
                return page(failed: true)
            }
        }
        return page()
    }
}
