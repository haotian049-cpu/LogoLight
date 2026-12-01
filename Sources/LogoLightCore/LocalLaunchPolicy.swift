/// Launch isolation policy. Test/simulation/render flags keep runs strictly hardware-free.
public struct LocalLaunchPolicy: Equatable, Sendable {
    public static let isolationFlags = [
        "LOGOLIGHT_SIMULATE",
        "LOGOLIGHT_SMOKE_TEST",
        "LOGOLIGHT_RENDER_LOCAL_PANEL",
    ]

    public let hardware: Bool
    public let startOnPowerConnection: Bool

    public init(environment: [String: String]) {
        let isolated = Self.isolationFlags.contains { environment[$0] != nil }
        hardware = !isolated
        startOnPowerConnection = !isolated && environment["LOGOLIGHT_START_DISARMED"] == nil
    }
}

/// Reacts to power transitions after launch. The first reading establishes the current source.
public struct LightingPowerPolicy: Sendable {
    public enum Action: Equatable, Sendable { case none, startAdaptive, restore }
    public private(set) var pluggedIn: Bool?

    public init() {}

    public mutating func observe(_ pluggedIn: Bool?) -> Action {
        guard self.pluggedIn != pluggedIn else { return .none }
        let previous = self.pluggedIn
        self.pluggedIn = pluggedIn
        if pluggedIn == true, previous == false { return .startAdaptive }
        return previous == true ? .restore : .none
    }
}
