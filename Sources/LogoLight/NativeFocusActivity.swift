import Foundation
import LogoLightCore
#if LOGOLIGHT_NATIVE_ACTIVITY
import ActivityKit
#endif

/// Optional ActivityKit Live Activity bridge. Never accesses audio, hardware, or an independent timer.
@MainActor
final class NativeFocusActivity: FocusActivityDelivering {
    var onStatusChange: (@MainActor () -> Void)?
    private(set) var statusText = "灵动岛需使用 macOS 27.3 SDK 构建" {
        didSet { if statusText != oldValue { onStatusChange?() } }
    }
    private var cleanupTask: Task<Void, Never>?
    private var permitted: Bool {
        let env = ProcessInfo.processInfo.environment
        return env["LOGOLIGHT_SMOKE_TEST"] == nil
            && env["LOGOLIGHT_RENDER_LOCAL_PANEL"] == nil
            && Bundle.main.object(forInfoDictionaryKey: "NSSupportsLiveActivities") as? Bool == true
    }
    private var lastReminder: UUID?

    init() {
        #if LOGOLIGHT_NATIVE_ACTIVITY
        if #available(macOS 27.3, *) {
            statusText = "开始计时后自动同步至灵动岛"
        }
        #endif
        cleanupTask = Task { await self.removeStaleActivities() }
    }

    func removeStaleActivities() async {
        #if LOGOLIGHT_NATIVE_ACTIVITY
        guard permitted else { return }
        if #available(macOS 27.3, *) {
            await Self.cleanupNative()
        }
        #endif
    }

    func finishCleanup() async {
        await cleanupTask?.value
    }

    func create(_ snapshot: FocusActivitySnapshot) async throws -> String {
        Self.trace("create requested console=\(snapshot.console != nil)")
        await cleanupTask?.value
        #if LOGOLIGHT_NATIVE_ACTIVITY
        if #available(macOS 27.3, *), permitted {
            do {
                let activity = try Activity.request(
                    attributes: FocusActivityAttributes(sessionID: snapshot.sessionID.uuidString),
                    content: Self.content(snapshot),
                    pushType: nil
                )
                statusText = "已同步至灵动岛"
                if snapshot.reminderID != nil {
                    await update(id: activity.id, snapshot: snapshot)
                }
                Self.record(snapshot, operation: "created", activityID: activity.id)
                return activity.id
            } catch {
                Self.trace("create failed: \(error.localizedDescription)")
                if (error as? ActivityAuthorizationError) == .visibility {
                    statusText = "等待应用激活后显示灵动岛；计时正常运行"
                    throw FocusActivityCreationError.needsForeground
                }
                statusText = "灵动岛暂不可用：\(error.localizedDescription)；计时正常运行"
                throw error
            }
        }
        #endif
        Self.trace("native service unavailable in this launch")
        throw Unavailable.disabled
    }

    func update(id: String, snapshot: FocusActivitySnapshot) async {
        #if LOGOLIGHT_NATIVE_ACTIVITY
        if #available(macOS 27.3, *), permitted {
            let alert = snapshot.reminderID != nil && snapshot.reminderID != lastReminder
            if alert { lastReminder = snapshot.reminderID }
            await Self.updateNative(id: id, snapshot: snapshot, alert: alert)
            Self.record(snapshot, operation: "updated", activityID: id)
        }
        #endif
    }

    func end(id: String) async {
        #if LOGOLIGHT_NATIVE_ACTIVITY
        if #available(macOS 27.3, *), permitted {
            await Self.endNative(id: id)
        }
        #endif
    }

    nonisolated private static func trace(_ text: String) {
        guard ProcessInfo.processInfo.environment["LOGOLIGHT_DIAGNOSTICS"] == "1" else { return }
        FileHandle.standardError.write(Data(("ACTIVITY " + text + "\n").utf8))
    }

    #if LOGOLIGHT_NATIVE_ACTIVITY
    nonisolated private static func record(_ snapshot: FocusActivitySnapshot, operation: String, activityID: String) {
        guard ProcessInfo.processInfo.environment["LOGOLIGHT_DIAGNOSTICS"] == "1" else { return }
        let line = "ACTIVITY \(operation) id=\(activityID) console=\(snapshot.console != nil) page=\(snapshot.console?.page ?? -1) timer=\(snapshot.console?.timerState ?? "timer-only")\n"
        FileHandle.standardError.write(Data(line.utf8))
    }

    @available(macOS 27.3, *)
    nonisolated private static func content(_ snapshot: FocusActivitySnapshot) -> ActivityContent<FocusActivityAttributes.ContentState> {
        let deadline = snapshot.deadline.map { Date().addingTimeInterval($0 - ProcessInfo.processInfo.systemUptime) }
        return ActivityContent(
            state: .init(
                phase: snapshot.phase.title,
                deadline: deadline,
                phaseSeconds: snapshot.phaseSeconds,
                frozenSeconds: snapshot.frozenSeconds,
                console: snapshot.console
            ),
            staleDate: deadline
        )
    }

    @available(macOS 27.3, *)
    nonisolated private static func cleanupNative() async {
        for activity in Activity<FocusActivityAttributes>.activities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }

    @available(macOS 27.3, *)
    nonisolated private static func updateNative(id: String, snapshot: FocusActivitySnapshot, alert: Bool) async {
        if let activity = Activity<FocusActivityAttributes>.activities.first(where: { $0.id == id }),
           activity.activityState == .active || activity.activityState == .stale {
            let reminder = alert ? AlertConfiguration(
                title: snapshot.phase == .rest ? "专注结束" : "休息结束",
                body: snapshot.phase == .rest ? "休息一下吧" : "开始下一轮？可选择是、否或调整时长",
                sound: .default
            ) : nil
            await activity.update(content(snapshot), alertConfiguration: reminder)
        }
    }

    @available(macOS 27.3, *)
    nonisolated private static func endNative(id: String) async {
        if let activity = Activity<FocusActivityAttributes>.activities.first(where: { $0.id == id }) {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }
    #endif

    private enum Unavailable: Error { case disabled }
}
