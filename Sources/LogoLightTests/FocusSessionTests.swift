import Foundation
import LogoLightCore

@MainActor
func focusSessionTests(_ t: TestHarness) {
    t.test("a delayed focus reminder gives a full break and waits indefinitely for consent") {
        var session = FocusSession(durations: FocusDurations(focus: 3_600, rest: 600))
        session.start(at: 0)
        t.expect(session.advance(at: 4_000, confirmNextRound: true)?.to == .rest)
        t.expectEqual(session.remaining(at: 4_000), 600)
        t.expect(session.advance(at: 4_600, confirmNextRound: true)?.from == .rest)
        t.expect(session.advance(at: 9_999, confirmNextRound: true) == nil && session.state == .stopped)
    }

    t.test("focus timer defaults to 60/10 minutes and bounds independent duration edits") {
        var durations = FocusDurations()
        t.expectEqual(durations.focus, 3_600)
        t.expectEqual(durations.rest, 600)
        durations.focus = .nan
        durations.rest = .infinity
        t.expectEqual(durations, FocusDurations())
        durations.focus = -1
        durations.rest = 99_999
        t.expectEqual(durations.focus, 60)
        t.expectEqual(durations.rest, 14_400)
    }

    t.test("both timer boundaries occur exactly once with canonical deadlines") {
        var timer = FocusSession()
        timer.start(at: 100)
        t.expectEqual(timer.remaining(at: 101), 3_599)
        t.expect(timer.advance(at: 3_699) == nil)
        let toRest = timer.advance(at: 3_700)
        t.expectEqual(toRest?.from, .focus)
        t.expectEqual(toRest?.to, .rest)
        t.expectEqual(timer.remaining(at: 3_700), 600)
        t.expect(timer.advance(at: 3_700) == nil)
        let toFocus = timer.advance(at: 4_300)
        t.expectEqual(toFocus?.from, .rest)
        t.expectEqual(toFocus?.to, .focus)
        t.expectEqual(timer.remaining(at: 4_300), 3_600)
    }

    t.test("duration edits preserve current phase and apply to subsequent phases") {
        var timer = FocusSession()
        timer.start(at: 0)
        timer.durations = FocusDurations(focus: 600, rest: 120)
        t.expectEqual(timer.remaining(at: 1_000), 2_600)
        _ = timer.advance(at: 3_600)
        t.expectEqual(timer.remaining(at: 3_600), 120)
        _ = timer.advance(at: 3_720)
        t.expectEqual(timer.remaining(at: 3_720), 600)
    }

    t.test("manual and sleep pauses freeze remaining time until explicit resume") {
        for reason in [FocusSession.PauseReason.manual, .sleep] {
            var timer = FocusSession()
            timer.start(at: 0)
            timer.pause(at: 100, reason: reason)
            t.expectEqual(timer.state, .paused)
            t.expectEqual(timer.remaining(at: 99_999), 3_500)
            t.expect(timer.advance(at: 99_999) == nil)
            timer.durations.focus = 60
            timer.resume(at: 99_999)
            t.expectEqual(timer.remaining(at: 100_000), 3_499)
            t.expect(timer.advance(at: 103_499) != nil)
        }
    }

    t.test("late timer reconciliation skips backlogs and handles exact cycle boundaries") {
        var timer = FocusSession(durations: FocusDurations(focus: 60, rest: 60))
        timer.start(at: 0)
        let event = timer.advance(at: 190)
        t.expectEqual(event?.to, .rest)
        t.expectEqual(event?.reconciledLate, true)
        t.expectEqual(timer.remaining(at: 190), 50)
        t.expect(timer.advance(at: 190) == nil)
        t.expect(timer.advance(at: 301) == nil, "a whole missed cycle must not spam boundaries")
        t.expectEqual(timer.phase, .rest)
        t.expectEqual(timer.remaining(at: 301), 59)
        let focus = timer.advance(at: 360)
        t.expectEqual(focus?.to, .focus)
        t.expectEqual(timer.remaining(at: 360), 60)
    }

    t.test("stop clears timer activity and invalid clock inputs cannot start or advance it") {
        var timer = FocusSession()
        for time in [Double.nan, .infinity, -1] { timer.start(at: time) }
        t.expectEqual(timer.state, .stopped)
        timer.start(at: 0)
        t.expect(timer.advance(at: .infinity) == nil)
        timer.pause(at: .nan)
        t.expectEqual(timer.state, .running)
        timer.stop()
        t.expectEqual(timer.phase, .focus)
        t.expect(timer.advance(at: 100_000) == nil)
        t.expectEqual(timer.remaining(at: 100_000), 3_600)
    }

    t.test("pausing at an expired deadline resumes one boundary without a notification backlog") {
        var timer = FocusSession(durations: FocusDurations(focus: 60, rest: 60))
        timer.start(at: 0)
        timer.pause(at: 60)
        t.expectEqual(timer.remaining(at: 1_000), 0)
        timer.resume(at: 1_000)
        t.expectEqual(timer.advance(at: 1_000)?.to, .rest)
        t.expect(timer.advance(at: 1_000) == nil)
    }
}
