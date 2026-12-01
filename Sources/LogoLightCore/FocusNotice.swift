import Foundation

@MainActor
public protocol FocusNoticeDelivering: AnyObject {
    func send(phase: FocusPhase, seconds: Double, id: String) async throws
    func cancel(ids: [String])
}

/// Presentation never changes the timer or lighting. Unique IDs prevent an old async
/// completion from cancelling a newer boundary's notification.
@MainActor
public final class FocusNoticePresenter {
    private let sink: any FocusNoticeDelivering
    private var task: Task<Void, Never>?
    private var generation: UInt64 = 0
    private var pending: [String] = []
    public init(sink: any FocusNoticeDelivering) { self.sink = sink }
    public func invalidate() {
        generation &+= 1
        task?.cancel(); task = nil
        if !pending.isEmpty { sink.cancel(ids: pending) }
        pending = []
    }
    public func present(phase: FocusPhase, seconds: Double) {
        invalidate()
        let version = generation
        let id = "focus-boundary-" + UUID().uuidString
        pending = [id]
        task = Task { [weak self, sink] in
            guard !Task.isCancelled else { return }
            do { try await sink.send(phase: phase, seconds: seconds, id: id) }
            catch { /* Denial/errors belong to the system presenter; the timer continues. */ }
            guard let self else { sink.cancel(ids: [id]); return }
            if Task.isCancelled || self.generation != version { sink.cancel(ids: [id]) }
        }
    }
}
