import SwiftUI
import TDLibKit

/// Keep the decoded photo and its retry state local to this message bubble.
struct TelegramMessagePhoto: View {
    let photo: Photo
    var spoiler = false

    var body: some View {
        if spoiler {
            TelegramMediaCover(label: "Reveal photo") { PhotoContent(photo: photo) }
                .id(photo.sizes.map { $0.photo.id })
        } else {
            PhotoContent(photo: photo).id(photo.sizes.map { $0.photo.id })
        }
    }

    private struct PhotoContent: View {
        let photo: Photo
        @State private var image: UIImage?
        @State private var failed = false
        @State private var attempt = 0

        #if os(watchOS)
        private let maxPixels = 512
        #else
        private let maxPixels = 1280
        #endif

        var body: some View {
            Group {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        #if os(iOS)
                        .frame(maxWidth: 240, maxHeight: 280)
                        #endif
                } else {
                    placeholder
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .task(id: attempt) {
                guard image == nil, !failed else { return }
                let loaded = await FileService.chatPhoto(photo, maxPixels: maxPixels)
                guard !Task.isCancelled else { return }
                image = loaded
                failed = loaded == nil
            }
        }

        private var placeholder: some View {
            Color.secondary.opacity(0.12)
                #if os(watchOS)
                .frame(height: 100)
                #else
                .frame(width: 180, height: 140)
                #endif
                .overlay {
                    if let bytes = photo.minithumbnail?.data, let preview = UIImage(data: bytes) {
                        Image(uiImage: preview).resizable().scaledToFill().opacity(0.45)
                    }
                }
                .overlay {
                    if failed {
                        Button {
                            failed = false
                            attempt += 1
                        } label: {
                            Label("Retry photo", systemImage: "arrow.clockwise")
                        }
                        .font(.caption.bold())
                        .buttonStyle(.borderedProminent)
                    } else {
                        ProgressView().accessibilityLabel("Loading photo")
                    }
                }
        }
    }
}

/// Defer creating the downloader or player until the person opens the spoiler.
struct TelegramMediaCover<Content: View>: View {
    let label: String
    @ViewBuilder let content: () -> Content
    @State private var revealed = false

    var body: some View {
        if revealed {
            content()
        } else {
            Button { revealed = true } label: {
                Label(label, systemImage: "eye.slash")
            }
            .buttonStyle(.bordered)
        }
    }
}
