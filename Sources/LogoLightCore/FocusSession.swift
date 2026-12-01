import Foundation

public enum FocusPhase: String, Sendable, Equatable {
    case focus, rest
    public var title: String { self == .focus ? "专注" : "休息" }
    public var next: FocusPhase { self == .focus ? .rest : .focus }
}

public struct FocusDurations: Sendable, Equatable {
    public static let defaultFocus: Double = 3_600
    public static let defaultRest: Double = 600

    public var focus: Double { didSet { focus = Self.bound(focus, fallback: Self.defaultFocus) } }
    public var rest: Double { didSet { rest = Self.bound(rest, fallback: Self.defaultRest) } }

    public init(focus: Double = Self.defaultFocus, rest: Double = Self.defaultRest) {
        self.focus = Self.bound(focus, fallback: Self.defaultFocus)
        self.rest = Self.bound(rest, fallback: Self.defaultRest)
    }

    private static func bound(_ seconds: Double, fallback: Double) -> Double {
        seconds.isFinite ? min(max(seconds, 60), 14_400) : fallback
    }

    public subscript(_ phase: FocusPhase) -> Double { phase == .focus ? focus : rest }
}

/// One canonical monotonic deadline; UI ticks and presentation never own a second countdown.
/// Settings edits affect the next phase. Sleep pauses until explicit resume.
public struct FocusSession: Sendable {
    public enum State: Sendable { case stopped, running, paused }
    public enum PauseReason: Sendable { case manual, sleep }
    public struct Boundary: Sendable, Equatable {
        public let from: FocusPhase
        public let to: FocusPhase
        public let reconciledLate: Bool
    }

    public var durations: FocusDurations
    public private(set) var state: State = .stopped
    public private(set) var phase: FocusPhase = .focus
    public private(set) var pauseReason: PauseReason?
    private var deadline: Double?
    private var frozen = 0.0
    private var phaseLength = FocusDurations.defaultFocus

    public init(durations: FocusDurations = FocusDurations()) {
        self.durations = durations
        self.phaseLength = durations.focus
    }

    /// The active phase keeps its original length when next-phase settings change.
    public var currentPhaseDuration: Double { state == .stopped ? durations.focus : phaseLength }

    private func valid(_ time: Double) -> Bool { time.isFinite && time >= 0 }

    public func remaining(at time: Double) -> Double {
        switch state {
        case .stopped: return durations.focus
        case .paused: return frozen
        case .running:
            guard valid(time), let deadline else { return phaseLength }
            return max(0, min(phaseLength, deadline - time))
        }
    }

    public mutating func start(at time: Double) {
        guard valid(time), (time + durations.focus).isFinite, time + durations.focus > time else { return }
        phase = .focus
        phaseLength = durations.focus
        frozen = phaseLength
        deadline = time + phaseLength
        state = .running
        pauseReason = nil
    }

    public mutating func pause(at time: Double, reason: PauseReason = .manual) {
        guard state == .running, valid(time) else { return }
        frozen = remaining(at: time)
        deadline = nil
        state = .paused
        pauseReason = reason
    }

    public mutating func resume(at time: Double) {
        guard state == .paused, valid(time), (time + frozen).isFinite else { return }
        deadline = time + frozen
        state = .running
        pauseReason = nil
    }

    public mutating func stop() {
        state = .stopped
        phase = .focus
        pauseReason = nil
        deadline = nil
        frozen = 0
        phaseLength = durations.focus
    }

    /// Late callbacks reconcile to the current phase with at most one boundary event,
    /// rather than replaying overdue notifications. An entire missed cycle produces none.
    public mutating func advance(at time: Double, confirmNextRound: Bool = false) -> Boundary? {
        guard state == .running, valid(time), let oldDeadline = deadline, time >= oldDeadline else { return nil }
        let oldPhase = phase
        let first = phase.next
        let late = time - oldDeadline
        if confirmNextRound {
            if oldPhase == .rest {
                stop()
            } else {
                phase = .rest
                phaseLength = durations.rest
                frozen = phaseLength
                deadline = time + phaseLength
            }
            return Boundary(from: oldPhase, to: phase, reconciledLate: late > 0)
        }
        let cycle = durations.focus + durations.rest
        let offset = late.truncatingRemainder(dividingBy: cycle)
        let firstLength = durations[first]
        let nextPhase = offset < firstLength ? first : first.next
        let remaining = offset < firstLength ? firstLength - offset : cycle - offset
        guard (time + remaining).isFinite else { stop(); return nil }
        phase = nextPhase
        phaseLength = durations[nextPhase]
        deadline = time + remaining
        frozen = remaining
        guard phase != oldPhase else { return nil }
        return Boundary(from: oldPhase, to: phase, reconciledLate: late >= firstLength)
    }
}
