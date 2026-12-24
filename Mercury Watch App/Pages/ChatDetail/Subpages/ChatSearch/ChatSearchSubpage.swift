import SwiftUI
import AgentCore

struct TelegramSearchList: View {
    @State var search: TelegramSearch
    let deleted: Set<Int64>
    let register: (TelegramSearch) -> Void
    @State private var text = ""

    var body: some View {
        List {
            let visible = search.results.filter { !deleted.contains($0.id) }
            ForEach(visible) { hit in
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: hit.sender).font(.caption.bold())
                    Text(Date(timeIntervalSince1970: TimeInterval(hit.date)), format: .dateTime.year().month().day().hour().minute())
                        .font(.caption2).foregroundStyle(.secondary)
                    Text(verbatim: hit.preview).font(.callout).lineLimit(4)
                }
            }
            if search.loading {
                ProgressView()
            } else if search.failed {
                Button("Retry search") { search.more() }
            } else if !search.query.isEmpty {
                if visible.isEmpty {
                    Text(search.hasMore ? "No visible matches yet" : "No visible matches")
                }
                if search.hasMore { Button("Search older messages") { search.more() } }
            }
        }
        .navigationTitle("Search")
        .searchable(text: $text, prompt: "Search messages")
        .onChange(of: text) { _, value in search.search(value) }
        .onAppear { register(search) }
        .onDisappear { search.clear() }
    }
}
