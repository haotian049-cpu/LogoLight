import Foundation

/// Phase 1 controls. Values are finite and bounded before reaching the upstream animator.
public struct BreathingSettings: Equatable, Sendable {
    public var brightness: Double
    public var period: Double
    public var music: MusicSettings?
    public init(brightness: Double = 0.35, period: Double = 6.3, music: MusicSettings? = nil) {
        self.music = music
        self.brightness = brightness.isFinite ? min(max(brightness, 0.05), 1) : 0.35
        self.period = period.isFinite ? min(max(period, 4), 12) : 6.3
    }
}

/// Only the coordinator invokes this adapter; implementations must not install privileged helpers.
@MainActor
public protocol BreathingOutput: AnyObject {
    func start(_ settings: BreathingSettings) async throws
    func restoreAtStartup() throws
    func restore()
    func sleep()
    func checkHealth() throws
    var previewGlow: Double { get }
    var notice: String? { get }
    var diagnosticCounts: (global: Int, keyboard: Int)? { get }
}

public extension BreathingOutput {
    func checkHealth() throws {}
    var previewGlow: Double { 0 }
    var notice: String? { nil }
    var diagnosticCounts: (global: Int, keyboard: Int)? { nil }
}

/// Owns application-level effects and serializes restoration with an unfinished start.
@MainActor
public final class LightingCoordinator {
    public enum State: Equatable { case idle, starting, breathing, released, failed }
    private enum Command { case start(BreathingSettings), restore }
    private let makeOutput: @MainActor () throws -> any BreathingOutput
    private var output: (any BreathingOutput)?
    private var pending: Command?
    private var worker: Task<Void, Never>?
    private var interrupted = false
    public private(set) var state: State = .idle
    /// Settings changes only apply while an effect is enabled.
    public private(set) var isEnabled = false
    public private(set) var error: String?
    public var onChange: (@MainActor () -> Void)?
    public var previewGlow: Double { output?.previewGlow ?? 0 }
    public var notice: String? { output?.notice }
    public var diagnosticCounts: (global: Int, keyboard: Int)? { output?.diagnosticCounts }

    public init(makeOutput: @escaping @MainActor () throws -> any BreathingOutput) {
        self.makeOutput = makeOutput
    }
    public func restoreAtStartup() {
        guard worker == nil, !isEnabled else { return }
        do {
            // The previous version could leave the daemon's Logo mode disabled.
            try makeOutput().restoreAtStartup()
            error = nil
            state = .released
        } catch {
            self.error = error.localizedDescription
            state = .failed
        }
        onChange?()
    }
    public func start(_ settings: BreathingSettings) {
        isEnabled = true
        interrupted = false
        submit(.start(BreathingSettings(brightness: settings.brightness, period: settings.period, music: settings.music)))
    }
    public func updateSettings(_ settings: BreathingSettings) {
        guard isEnabled else { return }
        start(settings)
    }
    public func restore() {
        isEnabled = false
        interrupted = true
        submit(.restore)
    }
    public func sleep() {
        guard isEnabled || worker != nil else { return }
        isEnabled = false
        interrupted = true
        pending = worker == nil ? nil : .restore
        output?.sleep()
        // A start waiting on hardware still owns cleanup when it completes.
        if worker == nil { output?.restore() }
        if output != nil {
            state = .released
            do { try output?.checkHealth() } catch { self.error = error.localizedDescription; state = .failed }
            onChange?()
        }
    }
    // Coordinator itself never auto-wakes; the outer power policy decides whether AC wake resumes lighting.
    public func checkHealth() {
        guard worker == nil, state == .breathing else { return }
        do { try output?.checkHealth() } catch {
            isEnabled = false
            interrupted = true; pending = nil
            output?.restore()
            self.error = error.localizedDescription; state = .failed; onChange?()
        }
    }
    public func finish() async {
        isEnabled = false
        interrupted = true
        pending = worker == nil ? nil : .restore
        while let current = worker { await current.value }
        shutdown()
    }
    public func shutdown() {
        isEnabled = false
        interrupted = true
        pending = nil
        worker?.cancel()
        worker = nil
        output?.restore()
        state = output == nil ? .idle : .released
        do { try output?.checkHealth() } catch {
            self.error = error.localizedDescription; state = .failed
        }
        onChange?()
    }
    private func submit(_ command: Command) {
        pending = command
        guard worker == nil else { return }
        worker = Task { [weak self] in await self?.drain() }
    }
    private func drain() async {
        while let command = pending, !Task.isCancelled {
            pending = nil
            error = nil
            do {
                switch command {
                case let .start(settings):
                    state = .starting; onChange?()
                    if output == nil { output = try makeOutput() }
                    try await output?.start(settings)
                    try output?.checkHealth()
                    // Restore immediately if quit/sleep/stop arrived across the await.
                    if interrupted || Task.isCancelled {
                        output?.restore()
                        try output?.checkHealth()
                    }
                    else { state = .breathing }
                case .restore:
                    output?.restore()
                    try output?.checkHealth()
                    state = .released
                }
            } catch {
                // Rejected ownership must not write cleanup commands into another controller.
                if !(error is BreathingPreflightFailure) { output?.restore() }
                isEnabled = false
                self.error = error.localizedDescription
                state = .failed
                // A pending restore still runs. A failed start must not retry stale settings.
                if case .start? = pending { pending = nil }
            }
            onChange?()
        }
        worker = nil
    }
}

/// Reject rather than escalate. Used in simulation AND physical Phase 1 adapters.
public struct DeniedAdminShell: AdminShell {
    public init() {}
    public func run(script: String, prompt: String) throws { throw LocalControlError.privilegeDisabled }
}
public struct DeniedSudo: PasswordlessSudo {
    public init() {}
    public func run(_ command: PrivilegedCommand) async throws { throw LocalControlError.privilegeDisabled }
    public func canRun(_ command: PrivilegedCommand) async -> Bool { false }
}
public struct BreathingPreflightFailure: LocalizedError {
    public let reason: String
    public var errorDescription: String? { reason }
    public init(_ error: Error) { reason = error.localizedDescription }
}

public enum LocalControlError: LocalizedError {
    case privilegeDisabled, unavailable, notAwake, competingController, writeRejected
    public var errorDescription: String? {
        switch self {
        case .privilegeDisabled: "直接控制失败。管理员回退已禁用，请停止测试并检查设备。"
        case .unavailable: "这台 Mac 暂不支持直接控制 Logo 灯光。"
        case .notAwake: "请打开屏幕并唤醒内置显示器后再启动。"
        case .writeRejected: "灯光控制请求被拒绝，灯效已停止；恢复结果尚未确认，请按恢复说明处理。"
        case .competingController: "请先退出其他正在控制 Logo 灯光的应用。"
        }
    }
}

/// Reuses upstream hardware fades and cancellation; no separate effect writer or sleep inhibitor.
@MainActor
public final class ControllerBreathingOutput: BreathingOutput {
    private let controller: LogoController
    private var ownsHardware = false
    public var previewGlow: Double { controller.liveGlow }
    public var diagnosticCounts: (global: Int, keyboard: Int)? {
        service.map { ($0.globalAttempts, $0.keyboardAttempts) }
    }
    public var notice: String? {
        if let error = controller.animator?.soundFailure { return "音频不可用，已转为呼吸：" + error }
        return controller.animator?.isBreathingForSilence == true ? "持续静音，正在呼吸；声音恢复后自动响应。" : nil
    }
    private let service: CheckedBreathingService?
    private let preflight: @MainActor () throws -> Void
    public init(controller: LogoController, service: CheckedBreathingService? = nil,
                preflight: @escaping @MainActor () throws -> Void = {}) {
        self.controller = controller; self.service = service; self.preflight = preflight
    }
    public func checkHealth() throws {
        if service?.failed == true { throw LocalControlError.writeRejected }
    }
    public func start(_ settings: BreathingSettings) async throws {
        do {
            try preflight()
            guard controller.canControlDirectly, controller.status().isSupported else { throw LocalControlError.unavailable }
            guard controller.hasAwakeBuiltInDisplay else { throw LocalControlError.notAwake }
        } catch {
            ownsHardware = false
            controller.cancelLocalTasks()
            throw BreathingPreflightFailure(error)
        }
        ownsHardware = true
        controller.autoEnablesPasswordless = false
        controller.animator?.breathingPeriod = settings.period
        controller.animator?.musicSettings = settings.music
        controller.start(brightness: settings.brightness, effect: settings.music == nil ? .breathe : .sound,
                         lightsWithLidClosed: false)
        if controller.status().setting != .on { try await controller.set(.on) }
        try checkHealth()
    }
    public func restoreAtStartup() throws {
        try preflight()
        try controller.restoreEnabledLighting()
        try checkHealth()
    }
    public func restore() {
        guard ownsHardware else { return }
        ownsHardware = false
        controller.restoreNormalLighting()
    }
    public func sleep() {
        guard ownsHardware else { return }
        controller.displayDidSleep()
    }
}

/// Detect rejected private writes without changing the upstream driver. Lid/power writes are
/// forbidden here; the candidate cannot use the underlying service to enable closed-lid effects.
@MainActor
public final class CheckedBreathingService: LightEmitterService {
    private let base: any LightEmitterService
    public private(set) var failed = false
    public private(set) var globalAttempts = 0
    public private(set) var keyboardAttempts = 0
    public init(_ base: any LightEmitterService) { self.base = base }
    public func value(forKey key: String) -> Any? {
        let value = base.value(forKey: key)
        if ["LEPWMState", "LEBacklightMode"].contains(key), value == nil { failed = true }
        return value
    }
    public func setValue(_ value: NSNumber, forKey key: String) -> Bool {
        guard ["LEBacklightMode", "LEPWMFactorFadeDuration", "DisplayLogicalState"].contains(key) else {
            failed = true
            return false
        }
        globalAttempts += 1
        let accepted = base.setValue(value, forKey: key)
        if !accepted { failed = true }
        return accepted
    }
    public func setKeyboardValue(_ value: NSNumber, forKey key: String) {
        guard key == "DisplayLogicalState" else { failed = true; return }
        keyboardAttempts += 1
        base.setKeyboardValue(value, forKey: key)
    }
    public func setDisplaysValue(_ value: NSNumber, forKey key: String) { failed = true }
}
