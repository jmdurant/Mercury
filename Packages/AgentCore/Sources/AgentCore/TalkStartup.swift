import Foundation

/// Keep the most recent 12 seconds of mono PCM16 while the socket opens.
/// At 24 kHz this leaves three seconds of headroom in the relay upload queue.
public struct EarlyLiveAudio {
    private var bytes = Data()
    private let limit: Int

    public init(sampleRate: Int = 24_000) {
        limit = sampleRate * 2 * 12
    }

    public var sampleCount: Int { bytes.count / 2 }

    public mutating func append(_ data: Data) {
        guard data.count.isMultiple(of: 2) else { return }
        bytes.append(data)
        if bytes.count > limit { bytes.removeFirst(bytes.count - limit) }
    }

    public mutating func takeChunks() -> [Data] {
        let early = bytes
        bytes = Data()
        // Trimming the oldest samples can leave Data with a nonzero startIndex.
        return stride(from: early.startIndex, to: early.endIndex, by: 9600).map { offset in
            early.subdata(in: offset..<min(offset + 9600, early.endIndex))
        }
    }
}

/// The four-note bell the voice server plays while the agent thinks (rc-voice
/// thinkingChime), made here so it can play before Talk is connected.
public enum TalkChime {
    /// Raw PCM16 mono at 24 kHz, the Talk playback format.
    public static let pcm: Data = {
        let rate = 24_000
        let notes: [Double] = [784, 988, 1175, 1568]
        let noteSamples = Int((Double(rate) * 0.085).rounded())
        let gapSamples = Int((Double(rate) * 0.025).rounded())
        var pcm: [Int16] = []
        pcm.reserveCapacity((noteSamples + gapSamples) * notes.count)
        for freq in notes {
            for i in 0..<noteSamples {
                let t = Double(i) / Double(rate)
                // fast attack, gentle decay; a quiet octave overtone for a bell tone
                let envelope = min(1, Double(i) / (Double(rate) * 0.006)) * exp(-Double(i) / (Double(noteSamples) * 0.45))
                let tone = sin(2 * Double.pi * freq * t) + 0.25 * sin(4 * Double.pi * freq * t)
                pcm.append(Int16((tone * envelope * 0.16 * 32767).rounded()).littleEndian)
            }
            pcm.append(contentsOf: repeatElement(Int16(0), count: gapSamples))
        }
        return pcm.withUnsafeBytes { Data($0) }
    }()
}
