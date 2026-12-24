import Foundation

public enum MessageSegment: Identifiable, Equatable, Sendable {
    case prose(id: Int, text: String)
    case code(id: Int, language: String, code: String)

    public var id: Int {
        switch self {
        case .prose(let id, _), .code(let id, _, _): return id
        }
    }

    /// TDLib measures ranges in UTF-16. Never split a grapheme or discard
    /// message text when a server range is stale or malformed.
    public struct Preformatted: Codable, Hashable, Sendable {
        public let offset: Int
        public let length: Int
        public let language: String
        public init(offset: Int, length: Int, language: String) {
            self.offset = offset
            self.length = length
            self.language = language
        }
    }

    public static func parse(_ raw: String, blocks: [Preformatted] = []) -> [MessageSegment] {
        if !blocks.isEmpty {
            let fallback: [MessageSegment] = [.prose(id: 0, text: raw)]
            let count = raw.utf16.count
            var parts: [MessageSegment] = []
            var cursor = raw.startIndex
            for block in blocks.sorted(by: { $0.offset < $1.offset }) {
                guard block.offset >= 0, block.offset <= count, block.length > 0,
                      block.length <= count - block.offset else { return fallback }
                let start = raw.utf16.index(raw.utf16.startIndex, offsetBy: block.offset)
                let end = raw.utf16.index(start, offsetBy: block.length)
                guard let lower = start.samePosition(in: raw), let upper = end.samePosition(in: raw),
                      lower >= cursor else { return fallback }
                let range = lower..<upper
                if cursor < range.lowerBound {
                    parts.append(.prose(id: parts.count, text: String(raw[cursor..<range.lowerBound])))
                }
                parts.append(.code(id: parts.count, language: block.language, code: String(raw[range])))
                cursor = range.upperBound
            }
            if cursor < raw.endIndex { parts.append(.prose(id: parts.count, text: String(raw[cursor...]))) }
            return parts
        }
        guard raw.contains("```") else { return [.prose(id: 0, text: raw)] }
        let lines = raw.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var segments: [MessageSegment] = []
        var buffer: [String] = []
        var inCode = false
        var language = ""
        var nextId = 0

        func flush() {
            guard !buffer.isEmpty else { return }
            let joined = buffer.joined(separator: "\n")
            if inCode {
                segments.append(.code(id: nextId, language: language, code: joined))
            } else {
                let trimmed = joined.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    segments.append(.prose(id: nextId, text: trimmed))
                }
            }
            nextId += 1
            buffer.removeAll()
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if inCode {
                    flush()
                    inCode = false
                    language = ""
                } else {
                    flush()
                    inCode = true
                    language = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                }
            } else {
                buffer.append(line)
            }
        }
        flush()
        return segments.isEmpty ? [.prose(id: 0, text: raw)] : segments
    }
}
