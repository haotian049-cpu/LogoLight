import Foundation

/// A projection of the canonical monotonic timer, never a second timer.
public struct FocusActivitySnapshot: Equatable, Sendable {
    public let sessionID: UUID
    public let phase: FocusPhase
    public let deadline: Double?
    public let phaseSeconds: Double
    public let frozenSeconds: Int
    public let clockRevision: UInt64
    public let console: IslandConsoleState?
    public let reminderID: UUID?
    public init(sessionID: UUID, session: FocusSession, now: Double, clockRevision: UInt64 = 0,
                console: IslandConsoleState? = nil, reminderID: UUID? = nil) {
        self.reminderID = reminderID
        self.console = console
        self.sessionID = sessionID
        self.clockRevision = clockRevision
        phase = session.phase
        phaseSeconds = session.currentPhaseDuration
        let remaining = session.remaining(at: now)
        deadline = session.state == .running ? ((now + remaining) * 1_000).rounded() / 1_000 : nil
        frozenSeconds = session.state == .paused ? Int(ceil(remaining)) : 0
    }
}

@MainActor
public protocol FocusActivityDelivering: AnyObject {
    func create(_ snapshot: FocusActivitySnapshot) async throws -> String
    func update(id: String, snapshot: FocusActivitySnapshot) async
    func end(id: String) async
}
public enum FocusActivityCreationError: Error { case needsForeground }

/// One serialized worker. Late creations are ended before another session is created.
@MainActor
public final class FocusActivityPresenter {
    private let sink: any FocusActivityDelivering
    private var desired: FocusActivitySnapshot?
    private var sent: FocusActivitySnapshot?
    private var activeID: String?
    private var worker: Task<Void, Never>?
    private var closed = false
    private var rejectedSession: UUID?
    private var retryOnActivation = false
    public init(sink: any FocusActivityDelivering) { self.sink = sink }
    public func submit(_ snapshot: FocusActivitySnapshot?) {
        guard !closed, desired != snapshot else { return }
        if let snapshot, snapshot.sessionID == rejectedSession { return }
        desired = snapshot
        schedule()
    }
    private func schedule() {
        guard worker == nil else { return }
        worker = Task { await drain() }
    }
    private func drain() async {
        while true {
            if let id = activeID, sent?.sessionID != desired?.sessionID {
                activeID = nil; sent = nil
                await sink.end(id: id)
                continue
            }
            guard let next = desired else { break }
            if let id = activeID {
                guard sent != next else { break }
                await sink.update(id: id, snapshot: next)
                sent = next
            } else {
                do {
                    activeID = try await sink.create(next)
                    sent = next
                } catch {
                    // No retry loop. Explicit stop/start creates a new opportunity.
                    rejectedSession = next.sessionID
                    retryOnActivation = (error as? FocusActivityCreationError) == .needsForeground
                    if desired?.sessionID == next.sessionID { desired = nil }
                    continue
                }
            }
        }
        worker = nil
    }
    /// Only a genuine application activation can retry a foreground-eligibility failure.
    public func applicationBecameActive() {
        guard !closed, retryOnActivation else { return }
        retryOnActivation = false
        rejectedSession = nil
    }
    public func shutdown() async {
        closed = true; desired = nil
        schedule()
        await worker?.value
    }
}
