import Foundation
import LogoLightCore

@MainActor
private final class FakeActivities: FocusActivityDelivering {
    var creates: [FocusActivitySnapshot] = []
    var updates: [(String, FocusActivitySnapshot)] = []
    var ended: [String] = []
    var holdCreate = false
    var holdUpdate = false
    var gate: CheckedContinuation<Void, Never>?
    var fail = false
    var needsForeground = false
    func create(_ snapshot: FocusActivitySnapshot) async throws -> String {
        creates.append(snapshot)
        let id = String(creates.count)
        if holdCreate { holdCreate = false; await withCheckedContinuation { gate = $0 } }
        if fail { throw LocalControlError.unavailable }
        if needsForeground { throw FocusActivityCreationError.needsForeground }
        return id
    }
    func update(id: String, snapshot: FocusActivitySnapshot) async {
        updates.append((id, snapshot))
        if holdUpdate { holdUpdate = false; await withCheckedContinuation { gate = $0 } }
    }
    func end(id: String) async { ended.append(id) }
}

@MainActor
func focusActivityTests(_ t: TestHarness) async {
    t.test("remaining ring keeps active phase denominator across edits pause and resume") {
        var session = FocusSession(durations: FocusDurations(focus: 600, rest: 120))
        session.start(at: 100)
        session.durations.focus = 1200
        let id = UUID()
        let running = FocusActivitySnapshot(sessionID: id, session: session, now: 250)
        t.expectEqual(running.phaseSeconds, 600)
        session.pause(at: 250, reason: .manual)
        let paused = FocusActivitySnapshot(sessionID: id, session: session, now: 500)
        t.expectEqual(paused.phaseSeconds, 600)
        t.expectEqual(paused.frozenSeconds, 450)
        session.resume(at: 600)
        let resumed = FocusActivitySnapshot(sessionID: id, session: session, now: 600)
        t.expectEqual(resumed.phaseSeconds, 600)
        t.expectEqual(resumed.deadline, 1050)
        _ = session.advance(at: 1050)
        t.expectEqual(session.currentPhaseDuration, 120)
    }
    t.test("console gate rejects old views device epochs and late timer commands") {
        let gate = IslandCommandGate()
        let old = gate.token
        gate.invalidate()
        t.expectEqual(gate.check(token: old, timerToken: "timer", currentTimerToken: "timer",
            requestID: UUID().uuidString, action: .lightStart, value: 0, available: true), .reject)
        t.expectEqual(gate.check(token: gate.token, timerToken: "old", currentTimerToken: "new",
            requestID: UUID().uuidString, action: .timerPause, value: 0, available: true), .reject)
        for action in [IslandAction.lightStart, .page, .brightness] {
            t.expectEqual(gate.check(token: gate.token, timerToken: "t", currentTimerToken: "t",
                requestID: UUID().uuidString, action: action, value: 0, available: false), .reject)
        }
    }
    t.test("console gate deduplicates delivery and validates values before mutation") {
        let gate = IslandCommandGate(); let token = gate.token; let request = UUID().uuidString
        t.expectEqual(gate.check(token: token, timerToken: "t", currentTimerToken: "t", requestID: request,
                                action: .lightStart, value: 0, available: true), .accept)
        t.expectEqual(gate.check(token: token, timerToken: "t", currentTimerToken: "t", requestID: request,
                                action: .lightStart, value: 0, available: true), .duplicate)
        for (action, value) in [(IslandAction.brightness, 101), (.page, 2), (.focusMinutes, 0), (.restMinutes, 241), (.timerStart, 1)] {
            t.expectEqual(gate.check(token: gate.token, timerToken: "t", currentTimerToken: "t",
                requestID: UUID().uuidString, action: action, value: value, available: true), .reject)
        }
        t.expectEqual(gate.check(token: token, timerToken: "t", currentTimerToken: "t", requestID: UUID().uuidString,
                                action: .lightStart, value: 0, available: true), .reject)
    }
    t.test("OFF from prior display revision works but old device or dismissed console OFF is rejected") {
        let gate = IslandCommandGate(); let view = gate.token
        t.expectEqual(gate.check(token: view, timerToken: "t", currentTimerToken: "t",
            requestID: UUID().uuidString, action: .lightStart, value: 0, available: true), .accept)
        gate.invalidate() // asynchronous status or parameter refresh
        t.expectEqual(gate.check(token: view, timerToken: "t", currentTimerToken: "t",
            requestID: UUID().uuidString, action: .lightStop, value: 0, available: true), .accept)
        let oldDevice = gate.token; gate.invalidateSession()
        t.expectEqual(gate.check(token: oldDevice, timerToken: "t", currentTimerToken: "t",
            requestID: UUID().uuidString, action: .lightStop, value: 0, available: true), .reject)
    }
    func snapshot(_ id: UUID = UUID(), paused: Bool = false) -> FocusActivitySnapshot {
        var session = FocusSession(); session.start(at: 0)
        if paused { session.pause(at: 10) }
        return FocusActivitySnapshot(sessionID: id, session: session, now: 10)
    }
    func settle() async { for _ in 0..<200 { await Task.yield() } }
    t.test("activity projection stays fixed across ticks and reconciles missed whole cycles") {
        let id = UUID()
        var session = FocusSession(durations: FocusDurations(focus: 60, rest: 60))
        session.start(at: 0)
        let first = FocusActivitySnapshot(sessionID: id, session: session, now: 10)
        t.expectEqual(first, FocusActivitySnapshot(sessionID: id, session: session, now: 11))
        let clockChanged = FocusActivitySnapshot(sessionID: id, session: session, now: 11, clockRevision: 1)
        t.expect(clockChanged != first)
        t.expectEqual(clockChanged.deadline, first.deadline)
        t.expect(session.advance(at: 125) == nil)
        let late = FocusActivitySnapshot(sessionID: id, session: session, now: 125)
        t.expect(late != first)
        session.pause(at: 130)
        t.expectEqual(FocusActivitySnapshot(sessionID: id, session: session, now: 130),
                      FocusActivitySnapshot(sessionID: id, session: session, now: 50_000))
    }
    await t.test("late activity creation after OFF ends its own ID before new session") {
        let sink = FakeActivities(); sink.holdCreate = true
        let presenter = FocusActivityPresenter(sink: sink)
        presenter.submit(snapshot()); await settle()
        presenter.submit(nil)
        let next = snapshot(); presenter.submit(next)
        sink.gate?.resume(); sink.gate = nil; await settle()
        t.expectEqual(sink.ended, ["1"])
        t.expectEqual(sink.creates.last, next)
        await presenter.shutdown()
        t.expectEqual(sink.ended, ["1", "2"])
    }
    await t.test("pause during pending creation updates frozen state without another activity") {
        let sink = FakeActivities(); sink.holdCreate = true
        let presenter = FocusActivityPresenter(sink: sink); let id = UUID()
        presenter.submit(snapshot(id)); await settle()
        let paused = snapshot(id, paused: true); presenter.submit(paused)
        sink.gate?.resume(); sink.gate = nil; await settle()
        t.expectEqual(sink.creates.count, 1)
        t.expectEqual(sink.updates.last?.1, paused)
        await presenter.shutdown()
    }
    await t.test("updates serialize and shutdown waits for pending update then ends activity") {
        let sink = FakeActivities(); let presenter = FocusActivityPresenter(sink: sink)
        let id = UUID(); presenter.submit(snapshot(id)); await settle()
        sink.holdUpdate = true; presenter.submit(snapshot(id, paused: true)); await settle()
        var finished = false
        let stop = Task { await presenter.shutdown(); finished = true }
        await settle(); t.expect(!finished)
        sink.gate?.resume(); sink.gate = nil
        await stop.value
        t.expectEqual(sink.ended, ["1"])
        presenter.submit(snapshot()); await settle()
        t.expectEqual(sink.creates.count, 1)
    }
    await t.test("denied activity is not retried every tick and never changes timer") {
        let sink = FakeActivities(); sink.fail = true
        let presenter = FocusActivityPresenter(sink: sink); let same = snapshot()
        presenter.submit(same); await settle()
        for _ in 0..<5 { presenter.submit(same); await settle() }
        t.expectEqual(sink.creates.count, 1)
        sink.fail = false; presenter.submit(nil); presenter.submit(snapshot()); await settle()
        t.expectEqual(sink.creates.count, 2)
        await presenter.shutdown()
    }
    await t.test("foreground-only failure retries on a genuine activation but denial does not") {
        let sink = FakeActivities(); sink.needsForeground = true
        let presenter = FocusActivityPresenter(sink: sink); let value = snapshot()
        presenter.submit(value); await settle()
        presenter.submit(value); await settle()
        t.expectEqual(sink.creates.count, 1)
        sink.needsForeground = false
        presenter.applicationBecameActive(); presenter.submit(value); await settle()
        t.expectEqual(sink.creates.count, 2)
        await presenter.shutdown()
        let denied = FakeActivities(); denied.fail = true
        let p = FocusActivityPresenter(sink: denied)
        p.submit(value); await settle()
        p.applicationBecameActive(); p.submit(value); await settle()
        t.expectEqual(denied.creates.count, 1)
        await p.shutdown()
    }
}
