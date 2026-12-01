import Foundation
import LogoLightCore
import UserNotifications

@MainActor
final class FocusNotifications: NSObject, FocusNoticeDelivering, UNUserNotificationCenterDelegate {
    private lazy var center: UNUserNotificationCenter = {
        let value = UNUserNotificationCenter.current()
        value.delegate = self
        return value
    }()
    private var isAvailable: Bool {
        let env = ProcessInfo.processInfo.environment
        return Bundle.main.bundleIdentifier != nil && env["LOGOLIGHT_SMOKE_TEST"] == nil
            && env["LOGOLIGHT_RENDER_LOCAL_PANEL"] == nil
    }
    private(set) var statusText = "启动计时器时请求系统通知授权"
    var onFallback: (() -> Void)?
    var onDecision: ((String) -> Void)?
    private var decisionID: String?

    /// Called only by an explicit timer Start/Resume, never startup or a boundary.
    func requestPermission() async {
        guard !Task.isCancelled else { return }
        guard isAvailable else { statusText = "当前预览不申请通知权限"; return }
        let actions = [("yes", "是，开始"), ("no", "否，结束"), ("adjust", "调整时长")].map { id, title in
            UNNotificationAction(identifier: id, title: title, options: id == "adjust" ? [.foreground] : [])
        }
        center.setNotificationCategories([UNNotificationCategory(identifier: "next-round", actions: actions, intentIdentifiers: [])])
        let settings = await center.notificationSettings()
        guard !Task.isCancelled else { return }
        do {
            if settings.authorizationStatus == .notDetermined {
                guard !Task.isCancelled else { return }
                let allowed = try await center.requestAuthorization(options: [.alert, .sound])
                guard !Task.isCancelled else { return }
                statusText = allowed ? "通知已授权；横幅由系统与专注模式决定" : "通知未授权，计时仍正常"
            } else {
                statusText = settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
                    ? "通知已授权；横幅由系统与专注模式决定" : "通知未授权，计时仍正常"
            }
        } catch { if !Task.isCancelled { statusText = "通知暂不可用，计时仍正常" } }
    }
    func send(phase: FocusPhase, seconds: Double, id: String) async throws {
        guard isAvailable, !Task.isCancelled else { return }
        let settings = await center.notificationSettings()
        guard !Task.isCancelled else { return }
        guard settings.authorizationStatus == .authorized, settings.alertSetting == .enabled, settings.alertStyle != .none else {
            statusText = "通知弹窗不可用，已请求岛内提醒"; onFallback?()
            return
        }
        let content = UNMutableNotificationContent()
        content.title = phase == .rest ? "专注结束，休息一下" : "休息结束，开始下一轮？"
        content.body = phase == .rest ? "休息 \(Int(seconds / 60)) 分钟。" : "下一轮专注 \(Int(seconds / 60)) 分钟。可以开始、结束或调整时长。"
        if phase == .focus { decisionID = id; content.categoryIdentifier = "next-round" }
        content.sound = .default
        do {
            try await center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
            if !Task.isCancelled { statusText = "通知已授权；横幅由系统与专注模式决定" }
        } catch {
            if !Task.isCancelled { statusText = "通知发送失败，已请求岛内提醒"; onFallback?() }
            throw error
        }
    }
    func cancel(ids: [String]) {
        guard isAvailable, !ids.isEmpty else { return }
        if let decisionID, ids.contains(decisionID) { self.decisionID = nil }
        center.removePendingNotificationRequests(withIdentifiers: ids)
        center.removeDeliveredNotifications(withIdentifiers: ids)
    }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        // Native presentation even while the popover is used; Focus/DND still govern delivery.
        completionHandler([.banner, .sound])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let id = response.notification.request.identifier, action = response.actionIdentifier
        await MainActor.run {
            guard decisionID == id else { return }
            onDecision?(action)
        }
    }
}
