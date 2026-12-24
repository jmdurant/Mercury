/// Each instance of the conversation owns its rows and retired IDs.
/// TDLib may report a result before the pending row arrives or history finishes loading.
public enum TelegramDelivery {
    public static func apply<Row: Identifiable>(_ result: Row, replacing temporary: Int64,
                                                rows: inout [Row], retired: inout Set<Int64>) where Row.ID == Int64 {
        if temporary != result.id { retired.insert(temporary) }
        guard !retired.contains(result.id) else {
            rows.removeAll { $0.id == temporary || $0.id == result.id }
            return
        }
        if let index = rows.firstIndex(where: { $0.id == temporary || $0.id == result.id }) {
            rows[index] = result
            rows = rows.enumerated().compactMap { offset, row in
                offset == index || (row.id != temporary && row.id != result.id) ? row : nil
            }
        } else {
            rows.append(result)
        }
    }

    public static func merge<Row: Identifiable>(history: [Row], live: [Row], retired: Set<Int64>) -> [Row] where Row.ID == Int64 {
        var seen = retired
        let current = live.filter { seen.insert($0.id).inserted }
        return history.filter { seen.insert($0.id).inserted } + current
    }
}
