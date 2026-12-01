import Foundation
import LogoLightCore

@MainActor
private func awaitAdaptive(_ predicate: @MainActor () -> Bool) async -> Bool {
    for _ in 0..<10_000 {
        if predicate() { return true }
        await Task.yield()
    }
    return predicate()
}

@MainActor
private func settleAdaptive() async {
    for _ in 0..<300 { await Task.yield() }
}

@MainActor
private func adaptiveFixture(_ preset: MusicPreset = .piano) -> Fixture {
    let f = Fixture(direct: true, timeDriven: true)
    f.controller.setBrightness(0.6)
    f.controller.animator?.musicSettings = MusicSettings(preset: preset)
    return f
}

@MainActor
func adaptiveSoundTests(_ t: TestHarness) async {
    print("\nMusic: fake-source animator integration (simulation only)")

    for preset in MusicPreset.allCases {
        await t.test("\(preset.rawValue) follows fake sound through the existing animator") {
            let f = adaptiveFixture(preset)
            defer { f.controller.restoreNormalLighting() }
            f.sound.level = 0.8
            f.controller.setEffect(.sound)
            let responding = await awaitAdaptive {
                f.sound.isListening && f.clock.now > 1 && f.controller.animator?.isBreathingForSilence == false
            }
            t.expect(responding)
            t.expectEqual(f.controller.effect, .sound)
            t.expectEqual(f.sound.starts, 1)
            t.expect(f.controller.animator?.soundFailure == nil)
            t.expect(f.daemon.level.isFinite && (0...1).contains(f.daemon.level))
            t.expect(f.daemon.log.contains("blank") || f.daemon.log.contains("unblank"))
        }
    }

    await t.test("short quiet phrase stays musical, sustained silence breathes, resumed sound returns") {
        let f = adaptiveFixture()
        defer { f.controller.restoreNormalLighting() }
        f.controller.setEffect(.sound)
        let startsQuiet = await awaitAdaptive {
            f.clock.now > 6 && f.controller.animator?.isBreathingForSilence == true
        }
        t.expect(startsQuiet)
        t.expect(f.sound.isListening)
        f.sound.level = 1
        let started = await awaitAdaptive {
            f.controller.animator?.isBreathingForSilence == false
        }
        t.expect(started)
        f.sound.level = 0
        let shortDeadline = f.clock.now + 1
        let quietPhrase = await awaitAdaptive { f.clock.now >= shortDeadline }
        t.expect(quietPhrase)
        t.expect(f.controller.animator?.isBreathingForSilence == false)
        t.expect(f.sound.isListening)
        f.sound.level = 1
        let resetDeadline = f.clock.now + 0.3
        let reset = await awaitAdaptive { f.clock.now >= resetDeadline }
        t.expect(reset)
        f.sound.level = 0
        let breathing = await awaitAdaptive { f.controller.animator?.isBreathingForSilence == true }
        t.expect(breathing)
        t.expect(f.sound.isListening, "silence fallback must retain its fake source to detect resume")
        t.expectEqual(f.controller.effect, .sound)
        t.expect(ControllerBreathingOutput(controller: f.controller).notice != nil)
        f.sound.level = 1
        let resumed = await awaitAdaptive { f.controller.animator?.isBreathingForSilence == false }
        t.expect(resumed)
        t.expect(f.sound.isListening)
        t.expectEqual(f.sound.starts, 1)
        t.expectEqual(f.sound.stops, 0)
        t.expect(ControllerBreathingOutput(controller: f.controller).notice == nil)
    }

    await t.test("OFF cancels silence breathing and source even when a canceled sleep returns late") {
        let f = adaptiveFixture(.pop)
        defer { f.controller.restoreNormalLighting() }
        f.clock.returnsWhenCancelledLate = true
        f.sound.level = 0
        f.controller.setEffect(.sound)
        let breathing = await awaitAdaptive { f.controller.animator?.isBreathingForSilence == true && f.clock.now > 0.2 }
        t.expect(breathing)
        try await f.controller.set(.off)
        let writes = f.daemon.log.count
        await settleAdaptive()
        t.expectEqual(f.daemon.log.count, writes)
        t.expect(!f.sound.isListening)
        t.expect(f.controller.animator?.isAnimating == false)
        t.expect(f.controller.animator?.isBreathingForSilence == false)
        t.expectEqual(f.controller.status().setting, .off)
    }

    await t.test("restore during fallback sleep prevents all stale writes after late cancellation") {
        let f = adaptiveFixture()
        defer { f.controller.restoreNormalLighting() }
        f.clock.returnsWhenCancelledLate = true
        f.sound.level = 0
        f.controller.setEffect(.sound)
        var restored = false
        var writesAtRestore = 0
        let elapse = f.clock.onSleep
        f.clock.onSleep = { seconds in
            elapse?(seconds)
            guard !restored, f.controller.animator?.isBreathingForSilence == true,
                  abs(seconds - 0.03) > 1e-6 else { return }
            restored = true
            f.controller.restoreNormalLighting()
            writesAtRestore = f.daemon.log.count
        }
        let didRestore = await awaitAdaptive { restored }
        t.expect(didRestore, "restore must interrupt a breathing fade sleep, not just the monitor")
        await settleAdaptive()
        t.expectEqual(f.daemon.log.count, writesAtRestore)
        t.expect(!f.sound.isListening)
        t.expect(f.controller.animator?.isAnimating == false)
        t.expect(f.controller.animator?.isBreathingForSilence == false)
        f.clock.onSleep = elapse
    }

    await t.test("permission start failure falls back to breathing and exposes a notice") {
        let f = adaptiveFixture()
        defer { f.controller.restoreNormalLighting() }
        let denied = SoundError.cannotListen(status: 1)
        f.sound.error = denied
        var reported: SoundError?
        f.controller.onSoundFailed = { reported = $0 as? SoundError }
        f.controller.setEffect(.sound)
        await settleAdaptive()
        t.expectEqual(reported, denied)
        t.expectEqual(f.controller.effect, .breathe)
        t.expect(f.controller.animator?.isPlaying == true)
        t.expect(!f.sound.isListening)
        t.expectEqual(f.sound.starts, 0)
        t.expect(f.controller.animator?.soundFailure != nil)
        t.expect(ControllerBreathingOutput(controller: f.controller).notice?.contains("音频不可用") == true)
    }

    await t.test("capture failure during fake playback stops source and enters reported breathing fallback") {
        let f = adaptiveFixture(.pop)
        defer { f.controller.restoreNormalLighting() }
        f.sound.level = 1
        f.controller.setEffect(.sound)
        let started = await awaitAdaptive {
            f.clock.now > 0.5 && f.controller.animator?.isBreathingForSilence == false
        }
        t.expect(started)
        var reported: SoundError?
        f.controller.onSoundFailed = { reported = $0 as? SoundError }
        let failure = SoundError.cannotListen(status: 2)
        f.sound.captureFailure = failure
        let fellBack = await awaitAdaptive { f.controller.effect == .breathe }
        t.expect(fellBack)
        t.expectEqual(reported, failure)
        t.expect(!f.sound.isListening)
        t.expectEqual(f.sound.stops, 1)
        t.expect(f.controller.animator?.isPlaying == true)
        t.expect(ControllerBreathingOutput(controller: f.controller).notice != nil)
    }
    await t.test("steady audible music has no breathing cycle and ignores breathing-period changes") {
        let f = adaptiveFixture(.pop)
        defer { f.controller.restoreNormalLighting() }
        f.controller.animator?.musicSettings = MusicSettings(preset: .pop, strength: 1, smoothing: 0.04)
        f.sound.level = 0.65
        f.controller.setEffect(.sound)
        let started = await awaitAdaptive { f.clock.now > 2 && f.controller.animator?.isBreathingForSilence == false }
        t.expect(started)
        f.daemon.trace = []
        var sawBreathing = false
        for period in [4.0, 12.0, 6.3] {
            f.controller.animator?.breathingPeriod = period
            let deadline = f.clock.now + 5
            for _ in 0..<10_000 {
                if f.clock.now >= deadline { break }
                sawBreathing = sawBreathing || f.controller.animator?.isBreathingForSilence == true
                await Task.yield()
            }
            t.expect(f.clock.now >= deadline)
        }
        let levels = f.daemon.trace?.map(\.level) ?? []
        t.expect(!sawBreathing)
        t.expectEqual(f.sound.starts, 1)
        t.expect(!levels.isEmpty)
        if let min = levels.min(), let max = levels.max() {
            t.expect(max - min < 0.06, "steady music changed by \(max - min) as breathing period changed")
        }
        f.sound.level = 0.1
        let lowDeadline = f.clock.now + 2
        _ = await awaitAdaptive { f.clock.now >= lowDeadline }
        let low = f.daemon.level
        f.sound.level = 1
        let highDeadline = f.clock.now + 2
        _ = await awaitAdaptive { f.clock.now >= highDeadline }
        t.expect(f.daemon.level > low + 0.1, "brightness must follow audio energy")
        t.expect(!sawBreathing)
    }

    for brightness in [0.25, 0.35, 0.6] {
        await t.test("Pop transients stay near dim peak at brightness \(brightness) with delayed monitoring") {
            let f = Fixture(direct: true, timeDriven: true)
            defer { f.controller.restoreNormalLighting() }
            f.controller.setBrightness(brightness)
            f.controller.animator?.musicSettings = MusicSettings(preset: .pop, strength: 1, smoothing: 0.04)
            let advance = f.clock.onSleep
            f.clock.onSleep = { seconds in
                advance?(seconds)
                if abs(seconds - 0.03) < 1e-6 { f.daemon.elapse(0.015) }
            }
            f.sound.script = { time in time.truncatingRemainder(dividingBy: 0.5) < 0.18 ? 1 : 0.2 }
            f.controller.setEffect(.sound)
            let start = f.clock.now + 2
            _ = await awaitAdaptive { f.clock.now >= start }
            f.daemon.trace = []
            let end = f.clock.now + 6
            _ = await awaitAdaptive { f.clock.now >= end }
            let levels = f.daemon.trace?.map(\.level) ?? []
            let peak = LogoAnimator.level(forBrightness: brightness)
            t.expect(!levels.isEmpty)
            if let max = levels.max(), let min = levels.min() {
                t.expect(max <= peak + 0.04, "peak \(max) exceeded requested \(peak) plus frame tolerance")
                t.expect(max - min > peak * 0.35, "transient contrast \(max - min) too small")
            }
            t.expect(f.controller.animator?.isBreathingForSilence == false)
        }
    }

}
