import AppKit
import LogoLightCore

/// Native timer UI backed by one canonical `FocusSession`; never touches audio capture or LED output.
@MainActor
final class FocusTimerController: NSObject, NSTextFieldDelegate {
    let view = NSStackView()
    private let title = NSTextField(labelWithString: "专注 / 休息计时")
    private let timeLabel = NSTextField(labelWithString: "")
    private let note = NSTextField(wrappingLabelWithString: "")
    private let focusField = NSTextField(string: "60")
    private let restField = NSTextField(string: "10")
    private let begin = NSButton(title: "开始计时", target: nil, action: nil)
    private let pauseButton = NSButton(title: "暂停", target: nil, action: nil)
    private let end = NSButton(title: "停止计时", target: nil, action: nil)

    private let notifications = FocusNotifications()
    private lazy var presenter = FocusNoticePresenter(sink: notifications)
    private let nativeActivity = NativeFocusActivity()
    private lazy var activityPresenter = FocusActivityPresenter(sink: nativeActivity)

    private var session = FocusSession()
    private var sessionID = UUID()
    private var consoleID = UUID()
    private var clockRevision: UInt64 = 0
    private var console: IslandConsoleState?
    private(set) var consolePinned = false
    private(set) var commandToken = UUID().uuidString
    private var awaitingDecision = false
    private var reminderID: UUID?
    private var tickTimer: Timer?
    private var permissionTask: Task<Void, Never>?
    private var isShuttingDown = false
    private var now: Double { ProcessInfo.processInfo.systemUptime }

    private let preferences: UserDefaults? = {
        let env = ProcessInfo.processInfo.environment
        let isolated = LocalLaunchPolicy.isolationFlags.contains { env[$0] != nil }
        return isolated ? nil : UserDefaults(suiteName: "local.logolight.Study.controls")
    }()

    var onAdjust: (@MainActor () -> Void)?
    var onDisplayChange: (@MainActor () -> Void)?
    var onEnsureForegroundForActivity: (@MainActor () -> Void)?

    var focusMinutes: Int { focusField.integerValue }
    var restMinutes: Int { restField.integerValue }

    var stateName: String {
        if awaitingDecision { return "decision" }
        switch session.state {
        case .running: return "running"
        case .paused: return "paused"
        case .stopped: return "stopped"
        }
    }

    var menuBarText: String {
        guard session.state != .stopped else { return "" }
        return session.phase.title + " " + formattedRemaining + (session.state == .paused ? " ⏸" : "")
    }

    private var formattedRemaining: String {
        let seconds = Int(ceil(session.remaining(at: now)))
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }

    override init() {
        super.init()
        notifications.onFallback = { [weak self] in
            self?.reminderID = UUID()
            self?.pinConsole(true)
            self?.refresh()
        }
        notifications.onDecision = { [weak self] action in
            guard let self, awaitingDecision else { return }
            switch action {
            case "yes": startOrResume()
            case "no": stopTimer()
            default:
                onAdjust?()
                focusField.window?.makeFirstResponder(focusField)
            }
        }
        nativeActivity.onStatusChange = { [weak self] in self?.refresh() }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(clockChanged),
            name: .NSSystemClockDidChange,
            object: nil
        )

        view.orientation = .vertical
        view.alignment = .leading
        view.spacing = 8

        title.font = .systemFont(ofSize: 14, weight: .medium)
        title.alignment = .center
        title.textColor = .secondaryLabelColor

        timeLabel.font = .monospacedDigitSystemFont(ofSize: 60, weight: .medium)
        timeLabel.alignment = .center
        timeLabel.lineBreakMode = .byClipping
        timeLabel.setContentCompressionResistancePriority(.required, for: .vertical)

        note.font = .systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor

        for field in [focusField, restField] {
            let formatter = NumberFormatter()
            formatter.allowsFloats = false
            formatter.minimum = 1
            formatter.maximum = 240
            field.formatter = formatter
            field.widthAnchor.constraint(equalToConstant: 48).isActive = true
            field.alignment = .right
            field.target = self
            field.action = #selector(editDurations)
            field.delegate = self
        }
        focusField.setAccessibilityLabel("专注分钟，修改从下一阶段生效")
        restField.setAccessibilityLabel("休息分钟，修改从下一阶段生效")

        let fields = NSStackView(views: [
            NSTextField(labelWithString: "专注"), focusField,
            NSTextField(labelWithString: "休息"), restField,
            NSTextField(labelWithString: "分钟"),
        ])
        let actions = NSStackView(views: [begin, pauseButton, end])
        actions.distribution = .fillEqually
        for (button, selector) in [
            (begin, #selector(startOrResume)),
            (pauseButton, #selector(pauseTimer)),
            (end, #selector(stopTimer)),
        ] {
            button.target = self
            button.action = selector
            button.bezelStyle = .rounded
        }
        for child in [title, timeLabel, fields, actions, note] {
            view.addArrangedSubview(child)
            child.widthAnchor.constraint(equalTo: view.widthAnchor).isActive = true
        }

        let focus = preferences?.object(forKey: "focusMinutes") as? Double ?? (FocusDurations.defaultFocus / 60)
        let rest = preferences?.object(forKey: "restMinutes") as? Double ?? (FocusDurations.defaultRest / 60)
        session.durations = FocusDurations(focus: focus * 60, rest: rest * 60)
        focusField.integerValue = Int(session.durations.focus / 60)
        restField.integerValue = Int(session.durations.rest / 60)
        refresh()
    }

    func sleep() {
        pause(reason: .sleep)
    }

    private func pause(reason: FocusSession.PauseReason) {
        guard session.state == .running else { return }
        commandToken = UUID().uuidString
        session.pause(at: now, reason: reason)
        permissionTask?.cancel()
        presenter.invalidate()
        stopTicking()
        refresh()
    }

    @objc private func startOrResume() {
        guard !isShuttingDown, session.state != .running else { return }
        awaitingDecision = false
        reminderID = nil
        editDurations()
        commandToken = UUID().uuidString
        presenter.invalidate()
        if session.state == .paused {
            session.resume(at: now)
        } else {
            sessionID = UUID()
            session.start(at: now)
        }
        onEnsureForegroundForActivity?()
        pinConsole(true)
        startTicking()
        refresh()
        permissionTask?.cancel()
        permissionTask = Task { [weak self] in
            guard let self else { return }
            await notifications.requestPermission()
            guard !Task.isCancelled, !isShuttingDown else { return }
            refresh()
        }
    }

    @objc private func pauseTimer() {
        pause(reason: .manual)
    }

    @objc private func stopTimer() {
        guard !isShuttingDown else { return }
        awaitingDecision = false
        reminderID = nil
        commandToken = UUID().uuidString
        session.stop()
        permissionTask?.cancel()
        presenter.invalidate()
        stopTicking()
        pinConsole(false)
        refresh()
    }

    @objc private func editDurations() {
        guard !isShuttingDown else { return }
        commandToken = UUID().uuidString
        session.durations = FocusDurations(
            focus: Double(focusField.integerValue) * 60,
            rest: Double(restField.integerValue) * 60
        )
        focusField.integerValue = Int(session.durations.focus / 60)
        restField.integerValue = Int(session.durations.rest / 60)
        preferences?.set(session.durations.focus / 60, forKey: "focusMinutes")
        preferences?.set(session.durations.rest / 60, forKey: "restMinutes")
        presenter.invalidate()
        refresh()
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        editDurations()
    }

    private func startTicking() {
        guard tickTimer == nil else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        tickTimer = timer
    }

    private func stopTicking() {
        tickTimer?.invalidate()
        tickTimer = nil
    }

    private func tick() {
        guard session.state == .running, !isShuttingDown else { return }
        if let boundary = session.advance(at: now, confirmNextRound: true) {
            reminderID = nil
            if boundary.from == .rest {
                awaitingDecision = true
                stopTicking()
            }
            commandToken = UUID().uuidString
            presenter.present(phase: boundary.to, seconds: session.durations[boundary.to])
        }
        refresh()
    }

    private func refresh() {
        updateActivity()
        let state = session.state == .running ? "进行中" : session.state == .paused ? "已暂停" : "未开始"
        title.stringValue = awaitingDecision ? "休息结束，开始下一轮？可先调整时长" : "\(session.phase.title) · \(state)"
        timeLabel.stringValue = formattedRemaining
        timeLabel.setAccessibilityLabel("\(session.phase.title)剩余时间 \(formattedRemaining)，\(state)")

        var detail = "计时不自动开灯。时长 1–240 分钟，修改从下一阶段生效。\n"
            + notifications.statusText + "\n" + nativeActivity.statusText
        if session.pauseReason == .sleep {
            detail = "睡眠/息屏已暂停，继续保留剩余时间。\n" + detail
        }
        note.stringValue = detail

        begin.title = awaitingDecision ? "是，开始" : (session.state == .paused ? "继续计时" : "开始计时")
        begin.isEnabled = !isShuttingDown && session.state != .running
        pauseButton.isEnabled = !isShuttingDown && session.state == .running
        end.title = awaitingDecision ? "否，结束" : "停止计时"
        end.isEnabled = !isShuttingDown && (session.state != .stopped || awaitingDecision)
        onDisplayChange?()
    }

    func shutdown() {
        isShuttingDown = true
        consolePinned = false
        commandToken = UUID().uuidString
        session.stop()
        presenter.invalidate()
        stopTicking()
        permissionTask?.cancel()
        refresh()
    }

    func finishPresentation() async {
        await activityPresenter.shutdown()
        await nativeActivity.finishCleanup()
    }

    @objc private func clockChanged() {
        clockRevision &+= 1
        refresh()
    }

    func setConsole(_ value: IslandConsoleState) {
        guard console != value else { return }
        console = value
        updateActivity()
    }

    func pinConsole(_ pinned: Bool) {
        guard !isShuttingDown else { return }
        if pinned && !consolePinned { consoleID = UUID() }
        consolePinned = pinned
        updateActivity()
    }

    private func updateActivity() {
        let shouldShow = session.state != .stopped || (awaitingDecision && consolePinned)
        activityPresenter.submit(
            shouldShow
                ? FocusActivitySnapshot(
                    sessionID: consolePinned ? consoleID : sessionID,
                    session: session,
                    now: now,
                    clockRevision: clockRevision,
                    console: consolePinned ? console : nil,
                    reminderID: reminderID
                )
                : nil
        )
    }

    func presentationBecameActive() {
        guard !isShuttingDown else { return }
        activityPresenter.applicationBecameActive()
        updateActivity()
    }

    func performIslandAction(_ action: IslandAction, value: Int) {
        guard !isShuttingDown else { return }
        switch action {
        case .timerStart: if session.state == .stopped { startOrResume() }
        case .timerResume: if session.state == .paused { startOrResume() }
        case .timerPause: pauseTimer()
        case .timerStop: stopTimer()
        case .focusMinutes: focusField.integerValue = value; editDurations()
        case .restMinutes: restField.integerValue = value; editDurations()
        default: break
        }
    }

    #if DEBUG
    func configurePreviewRunningState() {
        title.stringValue = "专注 · 进行中"
        timeLabel.stringValue = "59:59"
        begin.isEnabled = false
        pauseButton.isEnabled = true
        end.isEnabled = true
    }

    func restorePreviewIdleState() {
        refresh()
    }
    #endif
}
