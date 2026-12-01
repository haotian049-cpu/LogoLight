import Foundation

/// Minimal display payload shared between the host app and the sandboxed WidgetKit Live Activity extension.
public struct IslandConsoleState: Codable, Hashable, Sendable {
    public var token: String
    public var timerToken: String
    public var page: Int
    public var enabled: Bool
    public var brightness: Int
    public var focusMinutes: Int
    public var restMinutes: Int
    public var timerState: String

    public init(
        token: String,
        timerToken: String,
        page: Int,
        enabled: Bool,
        brightness: Int,
        focusMinutes: Int,
        restMinutes: Int,
        timerState: String
    ) {
        self.token = token
        self.timerToken = timerToken
        self.page = page
        self.enabled = enabled
        self.brightness = brightness
        self.focusMinutes = focusMinutes
        self.restMinutes = restMinutes
        self.timerState = timerState
    }
}

/// Closed allowlist of commands actually emitted by the Dynamic Island UI.
public enum IslandAction: String, Sendable, CaseIterable {
    case page, brightness
    case focusMinutes, restMinutes
    case timerStart, timerResume, timerPause, timerStop
    case lightStart, lightStop

    public func accepts(_ value: Int) -> Bool {
        switch self {
        case .page: (0...1).contains(value)
        case .brightness: (5...100).contains(value)
        case .focusMinutes, .restMinutes: (1...240).contains(value)
        default: value == 0
        }
    }
}

/// Rejects stale views, invalidated sessions, and duplicate intent deliveries before mutating app state.
@MainActor
public final class IslandCommandGate {
    private var epoch = UUID().uuidString
    public private(set) var token: String
    private var seen: [String] = []

    public enum Decision: Equatable { case accept, duplicate, reject }

    public init() {
        token = epoch + ":" + UUID().uuidString
    }

    public func invalidate() {
        token = epoch + ":" + UUID().uuidString
    }

    public func invalidateSession() {
        epoch = UUID().uuidString
        invalidate()
    }

    public func check(
        token: String,
        timerToken: String,
        currentTimerToken: String,
        requestID: String,
        action: IslandAction,
        value: Int,
        available: Bool
    ) -> Decision {
        guard available, UUID(uuidString: requestID) != nil else { return .reject }
        if seen.contains(requestID) { return .duplicate }
        let currentEpoch = token.split(separator: ":").first.map(String.init) == epoch
        guard (token == self.token || (action == .lightStop && currentEpoch)),
              action.accepts(value) else { return .reject }
        switch action {
        case .timerStart, .timerResume, .timerPause, .timerStop, .focusMinutes, .restMinutes:
            guard timerToken == currentTimerToken else { return .reject }
        default:
            break
        }
        seen.append(requestID)
        if seen.count > 256 { seen.removeFirst() }
        invalidate()
        return .accept
    }
}
