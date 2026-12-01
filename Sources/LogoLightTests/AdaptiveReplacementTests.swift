import Foundation
import LogoLightCore

/// Delays only the first breathing poll even after cancellation, like an already-completed sleep.
@MainActor
private final class BreathingSleepGate {
    let daemon: FakeDaemon
    var held: CheckedContinuation<Void, Never>?
    var heldOnce = false
    init(_ daemon: FakeDaemon) { self.daemon = daemon }
    func sleep(_ seconds: Double) async throws {
        try Task.checkCancellation()
        if !heldOnce, abs(seconds - 0.03) > 1e-6 {
            heldOnce = true
            await withCheckedContinuation { held = $0 }
            return // deliberately returns late after cancellation
        }
        daemon.elapse(seconds)
        await Task.yield()
        try Task.checkCancellation()
    }
}

@MainActor
func adaptiveReplacementTests(_ t: TestHarness) async {
    await t.test("stale monitor cleanup cannot stop or detach a replacement source and writer") {
        let daemon = FakeDaemon()
        daemon.timeDriven = true; daemon.stepPerRead = 0
        let gate = BreathingSleepGate(daemon)
        let source = FakeSound()
        var awake = true
        let animator = LogoAnimator(emitter: LightEmitter(service: daemon, clock: { daemon.time }),
            isDisplayAwake: { awake }, sleep: { try await gate.sleep($0) }, soundSource: source)
        animator.musicSettings = MusicSettings()
        animator.select(.sound)
        animator.resume()
        for _ in 0..<1000 { if gate.held != nil { break }; await Task.yield() }
        t.expect(gate.held != nil)
        // End the old monitor while its child cannot complete; then start a new session.
        awake = false
        for _ in 0..<300 { await Task.yield() }
        awake = true
        animator.resume()
        for _ in 0..<300 { await Task.yield() }
        t.expect(source.isListening)
        gate.held?.resume(); gate.held = nil
        for _ in 0..<500 { await Task.yield() }
        t.expect(source.isListening, "the old cleanup must not stop the new source")
        t.expect(animator.isBreathingForSilence, "the replacement child must retain its ownership handle")
        source.level = 1
        for _ in 0..<1000 { if !animator.isBreathingForSilence { break }; await Task.yield() }
        t.expect(!animator.isBreathingForSilence)
        t.expect(source.isListening)
        animator.pause()
        let writes = daemon.log.count
        for _ in 0..<300 { await Task.yield() }
        t.expectEqual(daemon.log.count, writes)
        t.expect(!source.isListening)
    }
}
