import Foundation

/// Shared calibration for tap-to-send and local Live. Never learn from speech.
struct VoiceNoiseFloor {
    private(set) var floor = 0.0025

    mutating func detectsSpeech(_ rms: Double) -> Bool {
        if rms > max(0.003, floor * 2.2, floor + 0.002) { return true }
        floor = max(0.0005, floor * 0.9 + rms * 0.1)
        return false
    }
}

/// Local Nemotron only. Work in 20 ms PCM16 frames regardless of the hardware
/// tap size. Speech streams immediately after onset, but the gateway hears
/// only the first 240 ms of a pause until we commit the turn.
struct LocalLiveInput {
    enum Event: Equatable {
        case interrupt
        case audio(Data)
        case finish
    }

    private static let frameBytes = 960 // 20 ms at 24 kHz, mono PCM16
    private static let preRollFrames = 12
    private static let quietFramesToSend = 12
    private static let endOfTurnFrames = 64 // 1.28 s, within the daemon's 3 s idle fallback
    private static let echoTailFrames = 20 // 400 ms, covers the server's 350 ms echo guard
    private static let interruptionWindow = 13
    private static let interruptionFrames = 9
    private static let interruptionCooldown = 45
    private var noise = VoiceNoiseFloor()
    private var remainder = Data()
    private var prefix = Data()
    private var deferred = Data()
    private var onset = 0
    private var quiet = 0
    private var streaming = false
    private var playing = false
    private var playbackFrames = 0
    private var interruptionLevels: [Bool] = []
    private var interruptionGap = 0
    private var tail = 0
    private var cooldown = 0
    private var waitingForReply = false

    mutating func awaitingReply(_ waiting: Bool) {
        waitingForReply = waiting
    }

    mutating func playbackStarted() {
        guard !playing else { return }
        playing = true
        playbackFrames = 0
        interruptionLevels.removeAll()
        interruptionGap = 0
        tail = 0
        prefix.removeAll()
        onset = 0
        remainder.removeAll()
    }

    mutating func playbackEnded() {
        guard playing else { return }
        playing = false
        // Keep fresh speech while the daemon ignores the speaker's echo tail.
        tail = Self.echoTailFrames
        prefix.removeAll()
        remainder.removeAll()
        onset = 0
    }

    mutating func acknowledgingPlayback() {
        // A delayed mark can arrive after the last sample left the speaker.
        if !playing && tail > 0 { tail = Self.echoTailFrames }
    }

    mutating func capture(_ data: Data) -> [Event] {
        var events: [Event] = []
        var batch = Data()
        remainder.append(data)
        while remainder.count >= Self.frameBytes {
            let frame = remainder.prefix(Self.frameBytes)
            remainder.removeFirst(Self.frameBytes)
            let rms = frame.withUnsafeBytes { bytes -> Double in
                var energy = 0.0
                for sample in bytes.bindMemory(to: Int16.self) {
                    let value = Double(Int16(littleEndian: sample)) / 32768
                    energy += value * value
                }
                return (energy / Double(Self.frameBytes / 2)).squareRoot()
            }
            if cooldown > 0 { cooldown -= 1 }
            if playing { playbackFrames += 1 }
            if tail > 0 { tail -= 1 }
            if playing && !(streaming && cooldown > 0) {
                // A late answer may start mid-capture. Require real near-end
                // speech even then, never interrupt on a pending quiet frame.
                let audible = rms >= max(0.018, noise.floor * 3)
                interruptionGap = audible ? 0 : interruptionGap + 1
                if cooldown > 0 || interruptionGap >= 2 || (!audible && prefix.isEmpty) {
                    interruptionLevels.removeAll()
                    prefix.removeAll()
                    continue
                }
                // Short consonants and dips between syllables are expected.
                // Require 9 strong frames in the most recent 260 ms.
                prefix.append(frame)
                interruptionLevels.append(rms >= max(0.042, noise.floor * 4))
                if interruptionLevels.count > Self.interruptionWindow {
                    interruptionLevels.removeFirst()
                    prefix.removeFirst(Self.frameBytes)
                }
                guard playbackFrames >= Self.interruptionWindow,
                      interruptionLevels.count >= 11,
                      interruptionLevels.filter({ $0 }).count >= Self.interruptionFrames else { continue }
                if !batch.isEmpty { events.append(.audio(batch)); batch = Data() }
                events.append(.interrupt)
                waitingForReply = false
                playing = false
                cooldown = Self.interruptionCooldown
                streaming = true
                quiet = 0
                deferred.append(prefix)
                prefix.removeAll()
                onset = 0
            } else if !streaming {
                // After playback, keep a short "yes" but don't save the
                // speaker's fading tail and play it back to the recognizer.
                let correcting = waitingForReply || tail > 0
                if correcting && rms < max(0.018, noise.floor * 3) {
                    onset = 0
                    prefix.removeAll()
                    continue
                }
                prefix.append(frame)
                if prefix.count > Self.preRollFrames * Self.frameBytes { prefix.removeFirst(Self.frameBytes) }
                onset = noise.detectsSpeech(rms) ? onset + 1 : 0
                guard onset >= (correcting ? 9 : 4) else { continue }
                if waitingForReply {
                    events.append(.interrupt)
                    waitingForReply = false
                    tail = 0
                }
                streaming = true
                quiet = 0
                deferred.append(prefix)
                prefix.removeAll()
                onset = 0
            } else if noise.detectsSpeech(rms) {
                quiet = 0
                deferred.append(frame)
            } else {
                quiet += 1
                if quiet <= Self.quietFramesToSend { deferred.append(frame) }
            }
            if (tail == 0 || quiet >= Self.endOfTurnFrames || deferred.count >= 48000) && !deferred.isEmpty {
                batch.append(deferred)
                deferred.removeAll()
            }
            if quiet >= Self.endOfTurnFrames {
                if !batch.isEmpty { events.append(.audio(batch)); batch = Data() }
                events.append(.finish)
                streaming = false
                quiet = 0
            }
        }
        if !batch.isEmpty { events.append(.audio(batch)) }
        return events
    }
}
