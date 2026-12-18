import Foundation

// The test runner compiles the watch's talk view model with these device doubles.
enum AVAudioApplication { static func requestRecordPermission() async -> Bool { true } }
final class PTTRuntimeSession { func start() {} ; func stop() {} }
final class CMMotionManager {
    struct Motion { var gravity: (x: Double, y: Double, z: Double) }
    let isDeviceMotionAvailable = false
    var deviceMotionUpdateInterval = 0.0
    func startDeviceMotionUpdates(to queue: OperationQueue, withHandler: @escaping (Motion?, Error?) -> Void) {}
    func stopDeviceMotionUpdates() {}
}
struct LoggerService { init(_ type: Any.Type) {} }
enum HapticService {
    static var starts = 0, accepted = 0
    static func pttTalkStarted() { starts += 1 }
    static func messageSent() { accepted += 1 }
    static func actionFailed() {}
}
extension FileManager { var tmpFolder: URL { temporaryDirectory } }
final class RecorderService {
    static var available = false
    static var duration = 0.0
    var elapsedTime: TimeInterval { Self.duration }
    init(recFilePath: URL) {}
    func initAudioRecorder() {}
    func startRecordingAudio() -> Bool { Self.available }
    func stopRecordingAudio() {}
}
final class SendMessageService {
    var fail = true
    var attempts: [URL] = []
    func sendVoiceNote(_ path: URL, _ duration: Int) async throws {
        attempts.append(path)
        if fail { throw URLError(.notConnectedToInternet) }
    }
}

@main struct WalkieCases {
    static func testAutoplay() {
        let suite = "mercury.autoplay.tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let first: Int64 = -1002345678912
        let other: Int64 = 9876543210
        let fresh = PTTStore(defaults: defaults)
        precondition(fresh.isAutoPlayEnabled && !fresh.shouldAutoPlay(in: first))

        // Retain chats previously selected via the antenna.
        defaults.set([first], forKey: "pttChatIds")
        let store = PTTStore(defaults: defaults)
        precondition(store.shouldAutoPlay(in: first) && !store.shouldAutoPlay(in: other))
        store[other] = true
        store[first] = false
        store.isAutoPlayEnabled = false
        let reopened = PTTStore(defaults: defaults)
        precondition(reopened[other] && !reopened.shouldAutoPlay(in: other))
        reopened.isAutoPlayEnabled = true
        precondition(reopened.shouldAutoPlay(in: other) && !reopened.shouldAutoPlay(in: first))
        reopened.clearAll()
        precondition(PTTStore(defaults: defaults).chatCount == 0)
        print("PASS: Telegram voice autoplay selections, persistence and Watch master switch")
    }

    @MainActor static func main() async throws {
        testAutoplay()
        let sender = SendMessageService()
        let vm = PTTTalkViewModel(sendService: sender)
        await vm.onAppear()
        vm.startTalking()
        precondition(vm.state == .idle && vm.errorMessage != nil && HapticService.starts == 0)
        RecorderService.available = true
        RecorderService.duration = 0.49
        vm.startTalking()
        vm.stopTalking()
        precondition(vm.state == .idle && sender.attempts.isEmpty)
        RecorderService.duration = 0.5
        vm.startTalking()
        vm.stopTalking()
        precondition(vm.state == .sending && HapticService.accepted == 0)
        while vm.state == .sending { await Task.yield() }
        precondition(vm.canRetrySend && HapticService.accepted == 0)
        vm.startTalking()
        precondition(vm.state == .idle)
        sender.fail = false
        vm.retrySend()
        while vm.state == .sending { await Task.yield() }
        precondition(!vm.canRetrySend && vm.errorMessage == nil && HapticService.accepted == 1)
        precondition(sender.attempts.count == 2 && sender.attempts[0] == sender.attempts[1])
        print("PASS: Walkie capture failure, minimum duration, send failure, and retry of the original recording")
    }
}
