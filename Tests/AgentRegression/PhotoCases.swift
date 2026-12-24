import Foundation
import ImageIO

// Stand-ins for the TDLib objects passed to the real file loader.
struct LocalFile {
    let path: String
    let isDownloadingCompleted: Bool
}

struct File {
    let id: Int
    let local: LocalFile

    init(_ id: Int, _ path: String = "", complete: Bool = false) {
        self.id = id
        self.local = LocalFile(path: path, isDownloadingCompleted: complete)
    }
}

struct PhotoSize {
    let width: Int
    let height: Int
    let photo: File

    init(_ file: File, pixels: Int = 800) {
        photo = file
        width = pixels
        height = pixels
    }
}

struct Photo {
    let sizes: [PhotoSize]
}

final class TDLibManager {
    static let shared = TDLibManager()
    var client: PhotoClient? = PhotoClient()
}

final class PhotoClient {
    var responses: [Int: File] = [:]
    var downloads: [Int] = []
    func downloadFile(fileId: Int, limit: Int64, offset: Int64, priority: Int,
                      synchronous: Bool, completion: @escaping (Result<File, Error>) -> Void) throws {
        precondition(synchronous && offset == 0 && limit == 0)
        downloads.append(fileId)
        if let file = responses[fileId] { completion(.success(file)) }
    }
}

struct LoggerService {
    enum Level { case error }
    init(_ type: Any.Type) {}
    func log(_ message: String, level: Level = .error) {}
}

#if os(macOS)
import AppKit
typealias UIImage = NSImage
extension NSImage {
    convenience init(cgImage: CGImage) {
        self.init(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }
}

@main
struct PhotoCases {
    static func main() async throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        let jpg = root.appendingPathComponent("sample.jpg")
        let context = CGContext(data: nil, width: 100, height: 50, bitsPerComponent: 8,
                                bytesPerRow: 400, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let output = CGImageDestinationCreateWithURL(jpg as CFURL, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImage(output, context.makeImage()!, nil)
        precondition(CGImageDestinationFinalize(output))
        for required in [true, false] {
            for eligible in [true, false] {
                let choices = TelegramPhotoChoices(requiresOnce: required, eligible: eligible)
                precondition(choices.allows(once: false) == !required)
                precondition(choices.allows(once: true) == eligible)
            }
        }
        print("PASS: view-once selection cannot fall back to normal delivery")
        let large = CGContext(data: nil, width: 3200, height: 1600, bitsPerComponent: 8,
                              bytesPerRow: 12800, space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let tagged = NSMutableData()
        let destination = CGImageDestinationCreateWithData(tagged, "public.jpeg" as CFString, 1, nil)!
        let tags: [CFString: Any] = [
            kCGImagePropertyOrientation: 6,
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 12.34, kCGImagePropertyGPSLatitudeRef: "N"],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFArtist: "Sensitive"]
        ]
        CGImageDestinationAddImage(destination, large.makeImage()!, tags as CFDictionary)
        precondition(CGImageDestinationFinalize(destination))
        func metadata(_ bytes: Data) -> [CFString: Any] {
            let source = CGImageSourceCreateWithData(bytes as CFData, nil)!
            return CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as! [CFString: Any]
        }
        precondition(metadata(tagged as Data)[kCGImagePropertyGPSDictionary] != nil)
        let upload = try TelegramPhotoUpload.prepare(tagged as Data)
        precondition(upload.width == 800 && upload.height == 1600)
        let cleaned = metadata(upload.jpeg)
        precondition(cleaned[kCGImagePropertyGPSDictionary] == nil)
        precondition(cleaned[kCGImagePropertyTIFFDictionary] == nil)
        precondition(cleaned[kCGImagePropertyPixelWidth] as? Int == 800)
        precondition(cleaned[kCGImagePropertyPixelHeight] as? Int == 1600)
        precondition((try? TelegramPhotoUpload.prepare(Data("bad image".utf8))) == nil)
        print("PASS: Telegram upload orientation, resizing, metadata removal and invalid input")
        let client = TDLibManager.shared.client!
        let ready = File(1, jpg.path, complete: true)
        client.responses[1] = ready
        let incomplete = File(1, jpg.path)
        let partial = await FileService.chatPhoto(Photo(sizes: [PhotoSize(incomplete)]), maxPixels: 32)
        precondition(client.downloads == [1] && partial?.size == NSSize(width: 32, height: 16))
        let missing = File(1, root.appendingPathComponent("evicted").path, complete: true)
        let restored = await FileService.getPath(for: missing)
        precondition(restored != nil && client.downloads == [1, 1])

        let broken = root.appendingPathComponent("broken.jpg")
        try Data("incomplete jpeg".utf8).write(to: broken)
        let bad = File(2, broken.path, complete: true)
        let cached = await FileService.chatPhoto(Photo(sizes: [
            PhotoSize(File(4)), PhotoSize(bad, pixels: 640), PhotoSize(ready, pixels: 320)
        ]), maxPixels: 800)
        precondition(cached != nil && client.downloads == [1, 1])
        client.responses[3] = File(3, jpg.path)
        let fallback = await FileService.chatPhoto(Photo(sizes: [
            PhotoSize(File(1), pixels: 320), PhotoSize(File(3), pixels: 800)
        ]), maxPixels: 800)
        precondition(fallback != nil && client.downloads.suffix(2) == [3, 1])

        client.responses[2] = File(2, jpg.path, complete: true)
        let refreshed = await FileService.chatPhoto(Photo(sizes: [PhotoSize(bad)]), maxPixels: 800)
        precondition(refreshed != nil && client.downloads.last == 2)

        // Resolving aliases must not allow a path outside the cache or temporary directory.
        let alias = root.appendingPathComponent("link")
        try manager.createSymbolicLink(at: alias, withDestinationURL: URL(fileURLWithPath: "/bin/sh"))
        let outside = File(5, alias.path, complete: true)
        client.responses[5] = outside
        let blocked = await FileService.getPath(for: outside)
        precondition(blocked == nil)
        let stalled = Photo(sizes: [PhotoSize(File(4))])
        let timeout = await FileService.chatPhoto(stalled, maxPixels: 800, timeout: .milliseconds(30))
        precondition(timeout == nil)
        client.responses[4] = File(4, jpg.path, complete: true)
        let retry = await FileService.chatPhoto(stalled, maxPixels: 800)
        precondition(retry != nil)
        print("PASS: Telegram photo completion, cache eviction, size fallback, downsampling, timeout and retry")
    }
}
#endif
