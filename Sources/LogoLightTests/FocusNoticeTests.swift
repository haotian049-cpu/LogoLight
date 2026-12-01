import Foundation
import LogoLightCore

@MainActor
private final class FakeFocusNotices: FocusNoticeDelivering {
    var sent: [(FocusPhase, String)] = []
    var cancelled: [String] = []
    var holdFirst = false
    var first: CheckedContinuation<Void, Never>?
    var fail = false
    func send(phase: FocusPhase, seconds: Double, id: String) async throws {
        sent.append((phase, id))
        if holdFirst, sent.count == 1 { await withCheckedContinuation { first = $0 } }
        if fail { throw LocalControlError.unavailable }
    }
    func cancel(ids: [String]) { cancelled += ids }
}

@MainActor
func focusNoticeTests(_ t: TestHarness) async {
    await t.test("both focus boundaries produce independent local-presentation requests") {
        let sink = FakeFocusNotices()
        let presenter = FocusNoticePresenter(sink: sink)
        presenter.present(phase: .rest, seconds: 600)
        for _ in 0..<100 { await Task.yield() }
        presenter.present(phase: .focus, seconds: 3_000)
        for _ in 0..<100 { await Task.yield() }
        t.expectEqual(sink.sent.map { $0.0 }, [.rest, .focus])
        t.expect(sink.sent[0].1 != sink.sent[1].1)
        presenter.invalidate()
    }
    await t.test("pause invalidation cancels even a late notification completion") {
        let sink = FakeFocusNotices(); sink.holdFirst = true
        let presenter = FocusNoticePresenter(sink: sink)
        presenter.present(phase: .rest, seconds: 600)
        for _ in 0..<100 { await Task.yield() }
        presenter.invalidate()
        let id = sink.sent.first?.1
        sink.first?.resume(); sink.first = nil
        for _ in 0..<100 { await Task.yield() }
        t.expect(id.map { sink.cancelled.contains($0) } == true)
    }
    await t.test("stale notice cannot cancel a newer boundary and denied delivery is harmless") {
        let sink = FakeFocusNotices(); sink.holdFirst = true
        let presenter = FocusNoticePresenter(sink: sink)
        presenter.present(phase: .rest, seconds: 600)
        for _ in 0..<100 { await Task.yield() }
        presenter.present(phase: .focus, seconds: 3_000)
        for _ in 0..<100 { await Task.yield() }
        let newest = sink.sent.last!.1
        sink.first?.resume(); sink.first = nil
        for _ in 0..<100 { await Task.yield() }
        t.expect(!sink.cancelled.contains(newest))
        presenter.invalidate()
        sink.fail = true
        presenter.present(phase: .rest, seconds: 600)
        for _ in 0..<100 { await Task.yield() }
        t.expectEqual(sink.sent.count, 3)
        presenter.invalidate()
    }
}
