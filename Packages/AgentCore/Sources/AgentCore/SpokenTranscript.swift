import Foundation

/// Follows a Talk reply as it is heard: splits it into sentences and finds the
/// one being spoken. Offsets count Characters of the reply text.
public enum SpokenTranscript {
    /// Typical realtime voice pace, used when no word timings are available.
    public static let charactersPerSecond = 15.0

    public struct Sentence: Equatable, Sendable {
        public let text: String
        /// Character offset in the reply just past this sentence.
        public let end: Int
    }

    private static let terminators: Set<Character> = [".", "!", "?", "…"]
    private static let closers: Set<Character> = [".", "!", "?", "…", "\"", "'", ")", "]", "”", "’"]

    public static func sentences(_ text: String) -> [Sentence] {
        let chars = Array(text)
        var result: [Sentence] = []
        var start = 0
        func emit(_ end: Int) {
            let piece = String(chars[start..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !piece.isEmpty { result.append(Sentence(text: piece, end: end)) }
            start = end
        }
        var i = 0
        while i < chars.count {
            if chars[i].isNewline {
                emit(i + 1)
            } else if terminators.contains(chars[i]) {
                var j = i + 1
                while j < chars.count, closers.contains(chars[j]) { j += 1 }
                // "3.5" and "e.g" stay together; a terminator only ends a sentence before whitespace.
                if j == chars.count || chars[j].isWhitespace { emit(j) }
                i = j
                continue
            }
            i += 1
        }
        if start < chars.count { emit(chars.count) }
        return result
    }

    /// The sentence containing `spokenCharacters`, or the last one once speech runs past the text.
    public static func activeIndex(in sentences: [Sentence], spokenCharacters: Int) -> Int? {
        guard !sentences.isEmpty else { return nil }
        return sentences.firstIndex { spokenCharacters < $0.end } ?? sentences.count - 1
    }

    /// Character offset just past the first `words` words of `text`.
    public static func characterOffset(afterWords words: Int, in text: String) -> Int {
        guard words > 0 else { return 0 }
        var count = 0
        var inWord = false
        for (offset, char) in text.enumerated() {
            let wordChar = isWordCharacter(char, inWord: inWord)
            if wordChar && !inWord {
                count += 1
                if count > words { return offset }
            }
            inWord = wordChar
        }
        return text.count
    }

    /// Duration of 16-bit mono PCM, or 0 when near-silent: GPT-Live streams silence between replies.
    public static func audibleSeconds(pcm16 data: Data, sampleRate: Double) -> Double {
        let samples = data.count / 2
        guard samples > 0, sampleRate > 0 else { return 0 }
        var sum = 0.0
        data.withUnsafeBytes { raw in
            for index in 0..<samples {
                let sample = Double(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: index * 2, as: Int16.self))) / 32768
                sum += sample * sample
            }
        }
        return (sum / Double(samples)).squareRoot() > 0.002 ? Double(samples) / sampleRate : 0
    }

    public static func wordCount(_ text: String) -> Int {
        var count = 0
        var inWord = false
        for char in text {
            let wordChar = isWordCharacter(char, inWord: inWord)
            if wordChar && !inWord { count += 1 }
            inWord = wordChar
        }
        return count
    }

    /// Letters and digits, plus apostrophes inside a word so "don't" counts once.
    private static func isWordCharacter(_ char: Character, inWord: Bool) -> Bool {
        char.isLetter || char.isNumber || (inWord && (char == "'" || char == "’"))
    }
}
