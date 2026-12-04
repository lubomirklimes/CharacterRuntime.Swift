// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.

import Testing
import Foundation

/// Native hardware and service integration tests (the machine's real-time audio output, its speech services). Their deterministic
/// counterparts (offline rendering, deterministic providers) are mandatory everywhere; these verify the real services.
///
/// Whether such a test runs is decided by its trait, before the test body runs and so before any audio engine, audio session or speech
/// service is created or queried:
/// - On macOS and on devices they run (a machine without the capability reports it and passes).
/// - On the iOS Simulator they are opt-in: its audio and speech services depend on the host Mac's audio hardware and may block in native
///   calls that no timeout can interrupt (a runner without an output device). `CHARACTERRUNTIME_NATIVE_TESTS=1` runs them there.
/// - `CHARACTERRUNTIME_REQUIRE_AUDIO=1` / `CHARACTERRUNTIME_REQUIRE_SPEECH=1` make a missing capability a failure (and run the tests on the
///   Simulator too).
///
/// xcodebuild passes environment variables to the test process only with the `TEST_RUNNER_` prefix, for example
/// `TEST_RUNNER_CHARACTERRUNTIME_NATIVE_TESTS=1 xcodebuild test …`.
enum NativeIntegration {
    static let environment = ProcessInfo.processInfo.environment
    static let audioRequired = environment["CHARACTERRUNTIME_REQUIRE_AUDIO"] == "1"
    static let speechRequired = environment["CHARACTERRUNTIME_REQUIRE_SPEECH"] == "1"
    static let optedIn = environment["CHARACTERRUNTIME_NATIVE_TESTS"] == "1"
    static var isSimulator: Bool {
        #if targetEnvironment(simulator)
        return true
        #else
        return false
        #endif
    }
    static var audioEnabled: Bool { !isSimulator || optedIn || audioRequired }
    static var speechEnabled: Bool { !isSimulator || optedIn || speechRequired }
}

extension Trait where Self == ConditionTrait {
    /// The test uses the machine's real-time audio output (an AVAudioEngine on the output device, or the shared audio session).
    static var nativeAudio: Self {
        .enabled(if: NativeIntegration.audioEnabled,
                 "Real-time audio output: opt-in on the iOS Simulator (CHARACTERRUNTIME_NATIVE_TESTS=1 or CHARACTERRUNTIME_REQUIRE_AUDIO=1)")
    }
    /// The test uses the system speech services (AVSpeechSynthesizer, the installed voices).
    static var nativeSpeech: Self {
        .enabled(if: NativeIntegration.speechEnabled,
                 "Speech services: opt-in on the iOS Simulator (CHARACTERRUNTIME_NATIVE_TESTS=1 or CHARACTERRUNTIME_REQUIRE_SPEECH=1)")
    }
}

/// Polls `condition` (yielding, then briefly sleeping) until it holds or `seconds` of wall time passed. Returns whether it holds. The
/// limit only bounds a callback or state change that never arrives; a condition that holds returns at once.
func eventually(within seconds: Double, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    var polls = 0
    while !condition() {
        if Date() >= deadline { return false }
        polls += 1
        if polls < 1_000 { await Task.yield() } else { try? await Task.sleep(nanoseconds: 1_000_000) }
    }
    return true
}

/// Set once by a task that finished (a test can wait for it with a bound instead of awaiting a value that might never come).
final class Finished: @unchecked Sendable {
    // @unchecked: `flag` is guarded by `lock`.
    private let lock = NSLock()
    private var flag = false
    func set() { lock.lock(); flag = true; lock.unlock() }
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return flag }
}

/// The value of `task` once it finished within `seconds`; otherwise the task is cancelled and the wait fails with `what` (it never
/// awaits a task that has not finished, so a request that never ends cannot hold the test).
@MainActor
func value<T>(of task: Task<T, Error>, finished: Finished, within seconds: Double, _ what: String) async throws -> T {
    guard await eventually(within: seconds, { finished.isSet }) else {
        task.cancel()
        throw TimedOut(what: what, seconds: seconds)
    }
    return try await task.value
}

struct TimedOut: Error, CustomStringConvertible {
    let what: String, seconds: Double
    var description: String { "\(what) did not finish within \(seconds) s" }
}
