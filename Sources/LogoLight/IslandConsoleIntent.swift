#if LOGOLIGHT_NATIVE_ACTIVITY
import AppIntents
import Foundation
import OSLog

/// LiveActivityIntent runs in the containing app. An extension has no handler and fails closed.
@available(macOS 27.3, *)
struct IslandConsoleIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "LogoLight 岛内控制"
    static let isDiscoverable = false
    static var supportedModes: IntentModes { .background }
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
    @Parameter(title: "会话") var token: String
    @Parameter(title: "操作") var action: String
    @Parameter(title: "数值") var value: Int
    @Parameter(title: "计时会话") var timerToken: String
    @Parameter(title: "请求") var requestID: String
    init() {}
    init(token: String, timerToken: String, action: String, value: Int = 0) {
        self.token = token; self.action = action; self.value = value
        self.timerToken = timerToken; requestID = UUID().uuidString
    }
    @MainActor static var handler: ((String, String, String, String, Int) -> Bool)?
    @MainActor
    func perform() async throws -> some IntentResult {
        let accepted = Self.handler?(token, timerToken, requestID, action, value) == true
        Logger(subsystem: "local.logolight.Study", category: "IslandIntent")
            .notice("Intent action=\(action, privacy: .public) hostHandler=\(Self.handler != nil) accepted=\(accepted)")
        guard accepted else { throw ConsoleUnavailable.stale }
        return .result()
    }
    private enum ConsoleUnavailable: Error { case stale }
}
#endif
