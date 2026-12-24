import Foundation
import SwiftUI
import AgentCore

struct MessageBody: View {
    let text: String
    let blocks: [MessageSegment.Preformatted]
    let canCopy: Bool
    let copy: (Int?) -> Void

    @Environment(\.openURL) var openURL
    @State var destination: URL?
    @State var confirmLink = false

    @ViewBuilder
    func proseText(_ value: String) -> some View {
        if value.contains("*") || value.contains("`") || value.contains("](") || value.contains("~~") || value.contains("_") {
            Text(LocalizedStringKey(value))
                .environment(\.openURL, OpenURLAction { url in
                    guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
                          let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else { return .discarded }
                    destination = url
                    confirmLink = true
                    return .handled
                })
        } else {
            Text(verbatim: value)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(MessageSegment.parse(text, blocks: blocks)) { part in
                switch part {
                case .prose(_, let prose):
                    if canCopy {
                        proseText(prose).contextMenu {
                            Button("Copy Text") { copy(nil) }
                        }
                    } else {
                        proseText(prose)
                    }
                case .code(let id, let language, let code):
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(verbatim: language.isEmpty ? "code" : language)
                                .font(.caption).lineLimit(1)
                            Spacer()
                            if canCopy {
                                Button("Copy code") { copy(id) }.font(.caption).buttonStyle(.bordered)
                            }
                        }
                        ScrollView(.horizontal) {
                            Text(verbatim: code).font(.system(.caption, design: .monospaced))
                        }
                    }
                    .padding(8)
                    .background(Color.black.opacity(0.12))
                    .cornerRadius(8)
                }
            }
        }
        .alert("Open link in browser?", isPresented: $confirmLink) {
            Button("Cancel", role: .cancel) { destination = nil }
            Button("Open") {
                if let destination { openURL(destination) }
                destination = nil
            }
        } message: {
            Text(verbatim: destination?.absoluteString ?? "")
        }
    }
}
