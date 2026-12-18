import Foundation
import Observation

/// A one-shot voice turn stays local until the user sends it. Live and
/// system Push to Talk use the streaming transport directly.
@Observable
public final class VoiceTurn {
    public enum Action { case keepListening, send, tooLong, noSpeech }
    public static let tapDuration: TimeInterval = 0.30
    public static let minimumSpeech: TimeInterval = 0.50
    public static let pause: TimeInterval = 1.50
    public static let maximumDuration: TimeInterval = 60
    public static let autoSendKey = "voiceAutoSendAfterPause"

    public private(set) var latched = false
    public private(set) var sending = false
    public private(set) var level: Double = 0
    public var autoSend: Bool {
        didSet { defaults.set(autoSend, forKey: Self.autoSendKey) }
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var recording = Data()
    @ObservationIgnored private var samples = 0
    @ObservationIgnored private var speech = 0
    @ObservationIgnored private var quiet = 0
    @ObservationIgnored private var noiseFloor = 0.0025
    @ObservationIgnored private var consecutive = 0
    @ObservationIgnored private var generation = UUID()

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        autoSend = defaults.bool(forKey: Self.autoSendKey)
    }

    /// A short press switches to one hands-free turn. A longer press
    /// finishes immediately, even when automatic sending is enabled.
    public func lift(after duration: TimeInterval) -> Action {
        if duration >= Self.tapDuration { return .send }
        latched = true
        return .keepListening
    }

    public func updateLevel(_ rms: Double) {
        let next = min(1, max(0, rms * 8))
        if abs(next - level) >= 0.04 { level = next }
    }

    /// Count PCM16 mono samples so audio callback sizes and UI stalls do
    /// not change the detector timings on different devices.
    public func capture(_ data: Data, rms: Double, sampleRate: Int) -> Action {
        guard !sending, sampleRate > 0, data.count.isMultiple(of: 2), !data.isEmpty else { return .keepListening }
        let count = data.count / 2
        samples += count
        if samples > sampleRate * Int(Self.maximumDuration) { return .tooLong }

        // Use normalized RMS (0...1). Adapt the floor only on quiet frames
        // so the speaker's own voice cannot keep raising the threshold.
        let threshold = max(0.003, noiseFloor * 2.2, noiseFloor + 0.002)
        let minimum = Int(Double(sampleRate) * Self.minimumSpeech)
        let onset = sampleRate / 12
        if rms > threshold {
            let previous = consecutive
            consecutive += count
            if consecutive >= onset {
                speech += previous < onset ? consecutive : count
                quiet = 0
            } else {
                quiet += count
            }
        } else {
            noiseFloor = max(0.0005, noiseFloor * 0.9 + rms * 0.1)
            consecutive = 0
            quiet += count
            if quiet > sampleRate / 2 && speech < minimum { speech = 0 }
        }
        // Keep soft words and a short pause. Compress long stretches of near
        // silence so the provider receives a single turn when the user sends.
        if quiet <= sampleRate / 4 || rms > noiseFloor * 1.2 { recording.append(data) }
        guard latched && autoSend else { return .keepListening }
        if speech >= minimum && consecutive == 0 &&
           quiet >= Int(Double(sampleRate) * Self.pause) { return .send }
        if quiet >= sampleRate * 10 { return .noSpeech }
        return .keepListening
    }

    public func reset() {
        generation = UUID()
        latched = false
        sending = false
        level = 0
        recording = Data()
        samples = 0
        speech = 0
        quiet = 0
        consecutive = 0
        noiseFloor = 0.0025
    }

    public func submit(to relay: OpenClawTalkRelay?, sendCustom: (Data) -> Void) {
        let data = recording
        reset()
        if let relay {
            if data.isEmpty { relay.finishInputTurn(); return }
            sending = true
            let current = generation
            relay.submitRecording(data) { [weak self] in
                guard let self, self.generation == current else { return }
                self.sending = false
            }
        } else if !data.isEmpty {
            for offset in stride(from: 0, to: data.count, by: 32000) {
                sendCustom(data.subdata(in: offset..<min(offset + 32000, data.count)))
            }
            sendCustom(ConversationInput.silence(sampleRate: 16000))
        }
    }
}
