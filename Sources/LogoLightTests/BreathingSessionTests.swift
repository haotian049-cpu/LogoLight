import Foundation
import LogoLightCore

@MainActor
private final class RecordingOutput: BreathingOutput {
    var events: [String] = []
    var continuation: CheckedContinuation<Void, Never>?
    var waits = false
    var fails = false
    func start(_ settings: BreathingSettings) async throws {
        events.append("start")
        if waits { await withCheckedContinuation { continuation = $0 } }
        if fails { throw LocalControlError.writeRejected }
    }
    func restoreAtStartup() throws { events.append("startup restore") }
    func restore() { events.append("restore") }
    func sleep() { events.append("sleep") }
    func checkHealth() throws { if fails { throw LocalControlError.writeRejected } }
}

@MainActor
private func settleSession() async { for _ in 0..<500 { await Task.yield() } }

@MainActor
func breathingSessionTests(_ t: TestHarness) async {
    t.test("breathing settings bound corrupt, infinite and negative inputs") {
        t.expectEqual(BreathingSettings(brightness: .nan, period: .infinity), BreathingSettings())
        t.expectEqual(BreathingSettings(brightness: 99, period: -1), BreathingSettings(brightness: 1, period: 4))
    }
    t.test("period scaling preserves direction, proportion and upstream default") {
        let f = Fixture(direct: true)
        let a = f.controller.animator!
        t.expectEqual(a.steps(for: .breathe, startingLit: true), LogoEffect.breathe.cycle(startingLit: true))
        for period in [4.0, 6.3, 12.0] {
            a.breathingPeriod = period
            let steps = a.steps(for: .breathe, startingLit: true)
            t.expect(abs(steps.reduce(0) { $0 + $1.fade + $1.hold } - period) < 1e-9)
            t.expectEqual(steps.map(\.lit), [true, false])
            t.expectEqual(a.steps(for: .pulse, startingLit: true), LogoEffect.pulse.cycle(startingLit: true))
        }
    }
    await t.test("disarmed startup sleep health quit never construct an output") {
        var creations = 0
        let c = LightingCoordinator { creations += 1; return RecordingOutput() }
        c.sleep(); c.checkHealth(); c.shutdown()
        await settleSession()
        t.expectEqual(creations, 0)
        t.expectEqual(c.state, .idle)
    }
    await t.test("restore before start has no output side effects") {
        var creations = 0
        let c = LightingCoordinator { creations += 1; return RecordingOutput() }
        c.restore(); await settleSession()
        t.expectEqual(creations, 0)
        t.expectEqual(c.state, .released)
    }
    await t.test("restoring native lighting releases the effect and keeps it stopped") {
        let output = RecordingOutput()
        var creations = 0
        let c = LightingCoordinator { creations += 1; return output }
        c.start(.init()); await settleSession()
        c.start(.init(period: 8)); await settleSession()
        c.restore(); await settleSession()
        c.sleep(); await settleSession()
        c.updateSettings(.init(period: 10)); await settleSession()
        t.expectEqual(creations, 1)
        t.expectEqual(output.events.filter { $0 == "start" }.count, 2)
        t.expectEqual(output.events, ["start", "start", "restore"])
        t.expectEqual(c.state, .released)
        c.shutdown()
    }
    await t.test("returning to native lighting during startup cancels the effect") {
        let output = RecordingOutput(); output.waits = true
        let c = LightingCoordinator { output }
        c.start(.init()); await settleSession()
        t.expect(output.continuation != nil)
        c.restore()
        t.expectEqual(output.events, ["start"])
        output.continuation?.resume(); output.continuation = nil
        await settleSession()
        t.expectEqual(output.events, ["start", "restore", "restore"])
        t.expectEqual(c.state, .released)
        t.expect(!c.isEnabled)
        c.shutdown()
    }
    await t.test("sleep during start prevents stale completion and requires explicit restart") {
        let output = RecordingOutput(); output.waits = true
        let c = LightingCoordinator { output }
        c.start(.init()); await settleSession(); c.sleep()
        output.continuation?.resume(); output.continuation = nil
        await settleSession()
        t.expect(c.state != .breathing)
        t.expectEqual(output.events.filter { $0 == "start" }.count, 1)
        c.shutdown()
    }
    await t.test("queued restoration survives sleep before worker starts") {
        let output = RecordingOutput()
        let c = LightingCoordinator { output }
        c.start(.init()); await settleSession()
        c.restore(); c.sleep(); await settleSession()
        t.expectEqual(c.state, .released)
        t.expectEqual(output.events.last, "restore")
        await c.finish()
    }
    await t.test("restoration during start survives subsequent sleep and quit") {
        let output = RecordingOutput(); output.waits = true
        let c = LightingCoordinator { output }
        c.start(.init()); await settleSession()
        c.restore(); c.sleep()
        output.continuation?.resume(); output.continuation = nil
        await c.finish()
        t.expectEqual(output.events.last, "restore")
        t.expectEqual(c.state, .released)
    }
    await t.test("restoration requested while finish waits is drained before exit") {
        let output = RecordingOutput(); output.waits = true
        let c = LightingCoordinator { output }
        c.start(.init()); await settleSession()
        let finishing = Task { await c.finish() }
        await settleSession()
        c.restore()
        output.continuation?.resume(); output.continuation = nil
        await finishing.value
        t.expectEqual(output.events.last, "restore")
        t.expectEqual(c.state, .released)
    }
    await t.test("startup error and later health failure stop and report restoration uncertainty") {
        let output = RecordingOutput(); output.fails = true
        let c = LightingCoordinator { output }
        c.start(.init()); await settleSession()
        t.expectEqual(c.state, .failed); t.expect(c.error != nil)
        output.fails = false
        c.start(.init()); await settleSession()
        t.expectEqual(c.state, .breathing)
        output.fails = true; c.checkHealth()
        t.expectEqual(c.state, .failed)
        t.expectEqual(output.events.last, "restore")
        c.shutdown()
    }
    await t.test("failed Return to System never reports released") {
        let output = RecordingOutput()
        let c = LightingCoordinator { output }
        c.start(.init()); await settleSession()
        output.fails = true
        c.restore(); await settleSession()
        t.expectEqual(c.state, .failed); t.expect(c.error != nil)
        await c.finish()
        t.expectEqual(c.state, .failed)
    }
    await t.test("each adapter start reruns physical preflight including unknown state") {
        let f = Fixture(direct: true, timeDriven: true)
        var allowed = true
        var checks = 0
        let output = ControllerBreathingOutput(controller: f.controller, preflight: {
            checks += 1
            if !allowed { throw LocalControlError.notAwake }
        })
        try await output.start(.init()); await settleSession()
        output.sleep()
        allowed = false
        let writes = f.daemon.log.count
        do { try await output.start(.init()); t.expect(false) } catch {}
        t.expectEqual(checks, 2)
        t.expectEqual(f.daemon.log.count, writes)
        output.restore()
    }
    await t.test("coordinator rejects reacquisition without writes, including subsequent quit") {
        let f = Fixture(direct: true, timeDriven: true)
        var allowed = true
        let output = ControllerBreathingOutput(controller: f.controller, preflight: {
            if !allowed { throw LocalControlError.competingController }
        })
        let c = LightingCoordinator { output }
        c.start(.init()); await settleSession()
        c.restore(); await settleSession()
        allowed = false
        let writes = f.daemon.log.count
        c.start(.init()); await settleSession()
        t.expectEqual(c.state, .failed)
        t.expectEqual(f.daemon.log.count, writes)
        await c.finish()
        t.expectEqual(f.daemon.log.count, writes)
        allowed = true
        c.start(.init()); await settleSession()
        t.expectEqual(c.state, .breathing)
        c.restore(); await settleSession(); await c.finish()
    }
    await t.test("sleep cancels active fake fade and no stale task resumes writes") {
        let f = Fixture(direct: true, timeDriven: true)
        let output = ControllerBreathingOutput(controller: f.controller)
        try await output.start(.init(period: 12))
        await settleSession()
        f.closeLid()
        output.sleep()
        let writes = f.daemon.log.count
        await settleSession()
        t.expectEqual(f.daemon.log.count, writes)
        t.expect(f.controller.animator?.isAnimating == false)
        output.restore()
    }
    await t.test("denied admin and sudo cannot execute even an accidental fallback") {
        t.expectThrows { try DeniedAdminShell().run(script: "anything", prompt: "anything") }
        t.expect(await DeniedSudo().canRun(CoreBrightnessSetting.command(for: .on)) == false)
        do { try await DeniedSudo().run(CoreBrightnessSetting.command(for: .on)); t.expect(false) } catch {}
    }
    t.test("checked service rejects lid power and display overrides without forwarding") {
        let daemon = FakeDaemon()
        let checked = CheckedBreathingService(daemon)
        let before = daemon.log
        t.expect(!checked.setValue(0, forKey: "ClamshellUpdate"))
        t.expect(!checked.setValue(2, forKey: "DisplayPowerStateEvent"))
        checked.setDisplaysValue(0, forKey: "ClamshellUpdate")
        checked.setKeyboardValue(0, forKey: "ClamshellUpdate")
        t.expectEqual(daemon.log, before)
        t.expect(checked.failed)
    }
    await t.test("upstream adapter stops fake breathing and never installs privilege or lid mode") {
        let f = Fixture(direct: true, timeDriven: true)
        let output = ControllerBreathingOutput(controller: f.controller)
        try await output.start(.init())
        await settleSession()
        t.expectEqual(f.controller.effect, .breathe)
        t.expectEqual(f.controller.brightness, 0.35)
        t.expectEqual(f.controller.lightsWithLidClosed, false)
        t.expect(!f.controller.autoEnablesPasswordless)
        output.restore()
        f.daemon.elapse(1)
        t.expectEqual(f.controller.status().setting, .on)
        t.expect(f.daemon.lit)
        t.expectEqual(f.daemon.fadeDuration, 0)
        t.expect(!f.daemon.log.contains("mode=0"))
        t.expect(f.controller.animator?.isAnimating == false)
        t.expect(!f.mac.ruleInstalled)
    }
    await t.test("startup recovers a logo previously switched off without starting an effect") {
        let f = Fixture(backlightMode: 0, direct: true, timeDriven: true)
        f.daemon.setHeld(at: 0, state: 2)
        f.daemon.fadeDuration = 1e6
        let c = LightingCoordinator { ControllerBreathingOutput(controller: f.controller) }
        c.restoreAtStartup()
        f.daemon.elapse(1)
        t.expectEqual(c.state, .released)
        t.expect(!c.isEnabled)
        t.expectEqual(f.controller.status().setting, .on)
        t.expect(f.daemon.lit)
        t.expectEqual(f.daemon.fadeDuration, 0)
        t.expect(f.controller.animator?.isAnimating == false)
        let writes = f.daemon.log
        c.sleep()
        await c.finish()
        t.expectEqual(f.daemon.log, writes)
    }
}
