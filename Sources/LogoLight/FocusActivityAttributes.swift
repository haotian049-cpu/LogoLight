#if LOGOLIGHT_NATIVE_ACTIVITY
import ActivityKit
import Foundation
#if !LOGOLIGHT_ACTIVITY_EXTENSION
import LogoLightCore
#endif

@available(macOS 27.3, *)
struct FocusActivityAttributes: ActivityAttributes, Sendable {
    struct ContentState: Codable, Hashable, Sendable {
        var phase: String
        var deadline: Date?
        var phaseSeconds: Double?
        var frozenSeconds: Int
        var console: IslandConsoleState?
    }
    var sessionID: String
}
#endif
