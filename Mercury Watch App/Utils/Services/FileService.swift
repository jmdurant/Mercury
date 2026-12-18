//
//  PhotoManager.swift
//  Mercury Watch App
//
//  Created by Alessandro Alberti on 14/05/24.
//

import SwiftUI
import TDLibKit
import Gzip
import ImageIO


class FileService {
    
    static let logger = LoggerService(FileService.self)
    
    static func getImage(for photo: File) async -> UIImage? {
        
        guard let imagePath = await FileService.getPath(for: photo) else {
            logger.log("imagePath is nil")
            return nil
        }
        
        guard let uiImage = UIImage(contentsOfFile: imagePath) else {
            logger.log("Unable to convert file to image")
            return nil
        }
        
        return uiImage
    }
    
    static func getFilePath(for file: File) async -> URL? {
        
        guard let path = await FileService.getPath(for: file) else {
            logger.log("path is nil")
            return nil
        }
        
        return URL(fileURLWithPath: path)
    }
    
    // A LocalFile path can refer to a partial download, or to a cache entry
    // that iOS evicted after TDLib supplied the message.
    private static func readablePath(_ file: File) -> String? {
        let local = file.local
        guard local.isDownloadingCompleted, local.path.hasPrefix("/") else { return nil }
        let manager = FileManager.default
        let url = URL(fileURLWithPath: local.path).resolvingSymlinksInPath().standardizedFileURL
        let roots = manager.urls(for: .cachesDirectory, in: .userDomainMask) + [manager.temporaryDirectory]
        // TDLib and Foundation can spell the same container /private/var or /var.
        guard roots.contains(where: {
            url.pathComponents.starts(with: $0.resolvingSymlinksInPath().standardizedFileURL.pathComponents)
        }), manager.isReadableFile(atPath: url.path),
           let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
           values.isRegularFile == true, (values.fileSize ?? 0) > 0 else { return nil }
        return url.path
    }

    static func getPath(for file: File) async -> String? {
        if let path = readablePath(file) { return path }
        return await downloadPath(for: file.id)
    }

    private static func downloadPath(for id: Int, timeout: Duration? = nil) async -> String? {
        guard !Task.isCancelled, let client = TDLibManager.shared.client else { return nil }

        // A synchronous TDLib download returns its final result via a callback.
        // Bound the wait without cancelling another consumer's download of this file.
        let (results, producer) = AsyncStream<File>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let timer = timeout.map { duration in
            Task {
                try await Task.sleep(for: duration)
                producer.finish()
            }
        }
        defer {
            timer?.cancel()
            producer.finish()
        }
        do {
            try client.downloadFile(fileId: id, limit: 0, offset: 0,
                                    priority: timeout == nil ? 4 : 16, synchronous: true) { result in
                if case .success(let downloaded) = result { producer.yield(downloaded) }
                producer.finish()
            }
            for await downloaded in results {
                guard !Task.isCancelled, client === TDLibManager.shared.client else { return nil }
                return readablePath(downloaded)
            }
        } catch {
            logger.log("Telegram download failed", level: .error)
        }
        return nil
    }

    static func chatPhoto(_ photo: Photo, maxPixels: Int, timeout: Duration = .seconds(20)) async -> UIImage? {
        // TDLib does not promise an ordering. Prefer an inline-sized variant,
        // and keep other sizes available when a cached JPEG cannot be decoded.
        let sizes = photo.sizes.sorted {
            abs(max($0.width, $0.height) - maxPixels) < abs(max($1.width, $1.height) - maxPixels)
        }
        for size in sizes where size.photo.local.isDownloadingCompleted {
            if Task.isCancelled { return nil }
            if let path = readablePath(size.photo), let image = decodePhoto(path, maxPixels: maxPixels) {
                return image
            }
        }
        // Ask for the current TDLib path even when the message claimed a
        // complete file. A stale or corrupt cache entry also needs recovery.
        var tried = Set<Int>()
        let deadline = ContinuousClock.now + timeout
        for size in sizes {
            let remaining = ContinuousClock.now.duration(to: deadline)
            guard !Task.isCancelled, remaining > .zero else { return nil }
            guard tried.insert(size.photo.id).inserted,
                  let path = await downloadPath(for: size.photo.id, timeout: remaining) else { continue }
            if let image = decodePhoto(path, maxPixels: maxPixels) { return image }
        }
        return nil
    }

    private static func decodePhoto(_ path: String, maxPixels: Int) -> UIImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels
        ]
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { return nil }
        return UIImage(cgImage: image)
    }

    static func getLottieJson(for tgsPath: URL) -> Data? {
        let zipPath = tgsPath.deletingPathExtension().appendingPathExtension("zip")

        do {
            // Change file extension
            if !FileManager.default.fileExists(atPath: zipPath.path) {
                try FileManager.default.copyItem(at: tgsPath, to: zipPath)
            }
            let sourceData = try Data(contentsOf: zipPath)
            let lottieJSONData = try sourceData.gunzipped()

            // Clean up temporary zip copy
            try? FileManager.default.removeItem(at: zipPath)

            return lottieJSONData
        } catch {
            try? FileManager.default.removeItem(at: zipPath)
            return nil
        }
    }
}
