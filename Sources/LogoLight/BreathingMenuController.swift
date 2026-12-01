import AppKit
import LogoLightCore
import OSLog

/// Primary status-bar item and native control window coordinator.
@MainActor
final class BreathingMenuController: NSObject, NSWindowDelegate {
    private static let silenceOptions = [3.0, 5.0, 10.0]

    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let viewController = NSViewController()
    private var controlWindow: NSWindow?

    private let summary = NSTextField(wrappingLabelWithString: "")
    private let modeNote = NSTextField(wrappingLabelWithString: "")
    private let focusTimer = FocusTimerController()
    private let startButton = NSButton(title: "呼吸", target: nil, action: nil)
    private let brightness = LogoSlider()
    private let brightnessCaption = NSTextField(labelWithString: "")
    private let period = LogoSlider()
    private let strength = LogoSlider()
    private let smoothing = LogoSlider()
    private let silencePicker = NSPopUpButton(frame: .zero, pullsDown: false)
    private let musicBox = NSStackView()

    private let islandGate = IslandCommandGate()
    private var islandPage = 0
    private var lastIslandStatus = ""
    private var displayedNotice: String?

    private let coordinator: LightingCoordinator
    private let hardware: Bool
    private let startOnPowerConnection: Bool
    private var powerPolicy = LightingPowerPolicy()
    private var needsInitialRestore: Bool
    private var resumeLightingOnWake = false
    private var quitting = false
    private var lastDiagnostic = 0.0

    private var observers: [NSObjectProtocol] = []
    private var healthTimer: Timer?
    private var lidObserver: LidObserver?
    private var powerObserver: BatteryObserver?

    private var isolatedRun: Bool {
        let env = ProcessInfo.processInfo.environment
        return LocalLaunchPolicy.isolationFlags.contains { env[$0] != nil }
    }

    private let savedControls: UserDefaults? = {
        let env = ProcessInfo.processInfo.environment
        guard !LocalLaunchPolicy.isolationFlags.contains(where: { env[$0] != nil }) else { return nil }
        return UserDefaults(suiteName: "local.logolight.Study.controls")
    }()

    init(hardware: Bool, startOnPowerConnection: Bool = false) {
        self.hardware = hardware
        self.startOnPowerConnection = startOnPowerConnection
        self.needsInitialRestore = hardware
        self.coordinator = Self.makeCoordinator(hardware: hardware)
        super.init()

        buildPanelView()
        item.isVisible = ProcessInfo.processInfo.environment["LOGOLIGHT_SMOKE_TEST"] != "1"
        item.button?.image = NSImage(systemSymbolName: "lightbulb", accessibilityDescription: "LogoLight")
        item.button?.target = self
        item.button?.action = #selector(openPanelFromMenuBar)

        coordinator.onChange = { [weak self] in self?.update() }
        focusTimer.onDisplayChange = { [weak self] in self?.update() }
        focusTimer.onAdjust = { [weak self] in self?.showPanel() }
        focusTimer.onEnsureForegroundForActivity = { [weak self] in
            #if LOGOLIGHT_NATIVE_ACTIVITY
            guard let self, !self.isolatedRun else { return }
            if NSApp.activationPolicy() != .regular {
                NSApp.setActivationPolicy(.regular)
            }
            if !NSApp.isActive {
                NSApp.activate(ignoringOtherApps: true)
            }
            #else
            _ = self
            #endif
        }

        #if LOGOLIGHT_NATIVE_ACTIVITY
        if #available(macOS 27.3, *) {
            IslandConsoleIntent.handler = { [weak self] token, timerToken, requestID, action, value in
                self?.handleIsland(
                    token: token,
                    timerToken: timerToken,
                    requestID: requestID,
                    actionName: action,
                    value: value
                ) ?? false
            }
        }
        #endif

        update()
        installSystemObservers()

        if hardware && !isolatedRun {
            powerSourceChanged()
            restoreInitialLightingIfAwake()
            powerObserver = BatteryObserver { [weak self] in self?.powerSourceChanged() }
        }

        if ProcessInfo.processInfo.environment["LOGOLIGHT_SMOKE_TEST"] == "1", !hardware {
            Task { [weak self] in await self?.runSmokeSuite() }
        }
    }

    // MARK: - Coordinator & Hardware Safety

    private static func makeCoordinator(hardware: Bool) -> LightingCoordinator {
        LightingCoordinator {
            if hardware {
                try physicalPreflight()
                let reader = LogoStatusReader()
                let checked = CoreBrightnessService().map { CheckedBreathingService($0) }
                let controller = LogoController(
                    reader: reader,
                    emitter: checked.map { LightEmitter(service: $0, clock: LightEmitter.uptime) },
                    admin: DeniedAdminShell(),
                    sudo: DeniedSudo(),
                    isRuleInstalled: { false },
                    soundSource: SystemSound.source()
                )
                return ControllerBreathingOutput(controller: controller, service: checked, preflight: physicalPreflight)
            }
            return ControllerBreathingOutput(controller: LogoController.simulated())
        }
    }

    private func installSystemObservers() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.suspendLighting()
                    self?.focusTimer.sleep()
                }
            })
        }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.restoreInitialLightingIfAwake()
                    self?.powerSourceChanged()
                    self?.resumeLightingIfSafe()
                }
            })
        }
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkPhysicalInterlock() }
        })
        observers.append(center.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.hardware,
                      self.coordinator.state == .breathing || self.coordinator.state == .starting else { return }
                do { try Self.physicalPreflight() } catch { self.coordinator.sleep() }
            }
        })
        if hardware {
            lidObserver = LidObserver { [weak self] in self?.checkPhysicalInterlock() }
        }
    }

    private static func physicalPreflight() throws {
        let reader = LogoStatusReader()
        guard reader.isLidClosed() == false, reader.isDisplayAwake() == true else {
            throw LocalControlError.notAwake
        }
        let competitors = NSWorkspace.shared.runningApplications.filter {
            $0.processIdentifier != ProcessInfo.processInfo.processIdentifier
                && $0.executableURL?.lastPathComponent == "LogoLight"
        }
        guard competitors.isEmpty, CodemanLoan.borrower(markerAt: CodemanLoan.markerURL) == nil else {
            throw LocalControlError.competingController
        }
    }

    private func checkPhysicalInterlock() {
        guard hardware, coordinator.state == .breathing || coordinator.state == .starting else { return }
        let reader = LogoStatusReader()
        let closed = reader.isLidClosed()
        let awake = reader.isDisplayAwake()
        if closed == true || awake == false {
            suspendLighting()
        } else if closed != false || awake != true || CodemanLoan.borrower(markerAt: CodemanLoan.markerURL) != nil {
            coordinator.sleep()
        }
    }

    // MARK: - Power & Session Transitions

    private func restoreInitialLightingIfAwake() {
        guard needsInitialRestore, !coordinator.isEnabled, hardware, !isolatedRun, !quitting else { return }
        let reader = LogoStatusReader()
        guard reader.isLidClosed() == false, reader.isDisplayAwake() == true else { return }
        coordinator.restoreAtStartup()
        needsInitialRestore = coordinator.state != .released
    }

    private func powerSourceChanged() {
        guard hardware, !isolatedRun, !quitting else { return }
        let previous = powerPolicy.pluggedIn
        switch powerPolicy.observe(Battery.powerState()?.isPluggedIn) {
        case .none:
            guard previous != powerPolicy.pluggedIn else { return }
        case .startAdaptive:
            if startOnPowerConnection || coordinator.isEnabled {
                resumeLightingOnWake = true
                resumeLightingIfSafe()
            }
        case .restore:
            resumeLightingOnWake = false
            if coordinator.isEnabled { restore() }
        }
        update()
    }

    private func suspendLighting() {
        if hardware && coordinator.isEnabled {
            resumeLightingOnWake = powerPolicy.pluggedIn == true
        }
        coordinator.sleep()
    }

    private func resumeLightingIfSafe() {
        guard resumeLightingOnWake, powerPolicy.pluggedIn == true, hardware, !quitting else { return }
        let reader = LogoStatusReader()
        guard reader.isLidClosed() == false, reader.isDisplayAwake() == true else { return }
        resumeLightingOnWake = false
        beginLighting()
    }

    private func updateHealthTimer() {
        let active = !quitting && (coordinator.state == .starting || coordinator.state == .breathing)
        guard active else {
            healthTimer?.invalidate()
            healthTimer = nil
            return
        }
        guard healthTimer == nil else { return }
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.checkPhysicalInterlock()
                self.coordinator.checkHealth()
                if self.displayedNotice != self.coordinator.notice { self.update() }
                self.recordDiagnostics()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        healthTimer = timer
    }

    private func recordDiagnostics() {
        guard ProcessInfo.processInfo.environment["LOGOLIGHT_DIAGNOSTICS"] == "1" else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastDiagnostic >= 5, let counts = coordinator.diagnosticCounts else { return }
        lastDiagnostic = now
        let line = "LOGOLIGHT metrics uptime=\(Int(now)) hardware=\(hardware) state=\(coordinator.state) globalAttempts=\(counts.global) keyboardAttempts=\(counts.keyboard)\n"
        FileHandle.standardError.write(Data(line.utf8))
    }

    // MARK: - View Construction & Window Management

    private func buildPanelView() {
        viewController.view = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 580))
        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        viewController.view.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: viewController.view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: viewController.view.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: viewController.view.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: viewController.view.bottomAnchor),
        ])

        let document = FlippedDocumentView()
        document.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = document

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(stack)
        NSLayoutConstraint.activate([
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: document.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -16),
        ])

        func fullWidth(_ view: NSView) {
            stack.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        let title = NSTextField(labelWithString: "LogoLight")
        title.font = .systemFont(ofSize: 16, weight: .semibold)
        let close = NSButton(
            image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "收起面板")!,
            target: self,
            action: #selector(closePanel)
        )
        close.bezelStyle = .inline
        fullWidth(NSStackView(views: [title, NSView(), close]))

        summary.font = .systemFont(ofSize: 12, weight: .medium)
        fullWidth(summary)

        modeNote.font = .systemFont(ofSize: 11)
        modeNote.textColor = .secondaryLabelColor
        fullWidth(modeNote)

        fullWidth(focusTimer.view)

        startButton.target = self
        startButton.action = #selector(start)
        startButton.bezelStyle = .rounded
        let restoreButton = NSButton(title: "恢复常亮", target: self, action: #selector(restore))
        restoreButton.bezelStyle = .rounded
        restoreButton.toolTip = "恢复系统原生灯光控制"
        let actions = NSStackView(views: [startButton, restoreButton])
        actions.distribution = .fillEqually
        fullWidth(actions)

        brightness.value = (0.35 - 0.05) / 0.95
        period.value = (6.3 - 4) / 8
        for (control, label) in [(brightness, "最高亮度（5–100%）"), (period, "呼吸周期（4–12 秒）")] {
            let caption = control === brightness ? brightnessCaption : NSTextField(labelWithString: label)
            caption.font = .systemFont(ofSize: 12)
            fullWidth(caption)
            fullWidth(control)
            control.heightAnchor.constraint(equalToConstant: 28).isActive = true
            control.onChange = { [weak self, weak control] _ in
                if control?.isTracking == false { self?.change() }
                self?.updateBrightnessCaption()
            }
            control.onTrackingEnded = { [weak self] in self?.change() }
            control.setAccessibilityLabel(label)
        }

        musicBox.orientation = .vertical
        musicBox.alignment = .leading
        musicBox.spacing = 6
        func musicRow(_ label: String, _ view: NSView) {
            let caption = NSTextField(labelWithString: label)
            caption.font = .systemFont(ofSize: 12)
            caption.widthAnchor.constraint(equalToConstant: 72).isActive = true
            let row = NSStackView(views: [caption, view])
            musicBox.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: musicBox.widthAnchor).isActive = true
        }

        strength.value = 0.6
        smoothing.value = 1.0
        for (control, label) in [(strength, "响应强度"), (smoothing, "平滑度")] {
            control.heightAnchor.constraint(equalToConstant: 28).isActive = true
            control.onChange = { [weak self, weak control] _ in
                if control?.isTracking == false { self?.change() }
            }
            control.onTrackingEnded = { [weak self] in self?.change() }
            control.setAccessibilityLabel(label)
            musicRow(label, control)
        }

        silencePicker.addItems(withTitles: ["静音 3 秒", "静音 5 秒", "静音 10 秒"])
        silencePicker.selectItem(at: 1)
        silencePicker.target = self
        silencePicker.action = #selector(change)
        musicRow("转为呼吸", silencePicker)
        fullWidth(musicBox)

        let quitButton = NSButton(title: "退出 LogoLight", target: self, action: #selector(quit))
        quitButton.bezelStyle = .rounded
        fullWidth(quitButton)

        restoreControls()
        viewController.view.layoutSubtreeIfNeeded()
    }

    @objc private func openPanelFromMenuBar() {
        showPanel()
    }

    func showPanel() {
        guard !quitting else { return }
        if !isolatedRun, NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        if controlWindow == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 350, height: 600),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            window.title = "LogoLight 控制台"
            window.isReleasedWhenClosed = false
            window.hidesOnDeactivate = false
            window.collectionBehavior = [.fullScreenAuxiliary, .canJoinAllSpaces]
            window.contentMinSize = NSSize(width: 320, height: 420)
            window.contentViewController = viewController
            window.delegate = self
            window.center()
            controlWindow = window
        }
        if controlWindow?.isMiniaturized == true {
            controlWindow?.deminiaturize(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
        controlWindow?.makeKeyAndOrderFront(nil)
        controlWindow?.makeMain()
    }

    @objc private func closePanel() {
        controlWindow?.orderOut(nil)
        restoreAccessoryPolicyIfIdle()
    }

    func windowWillClose(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in
            self?.restoreAccessoryPolicyIfIdle()
        }
    }

    private func restoreAccessoryPolicyIfIdle() {
        guard !isolatedRun,
              controlWindow?.isVisible != true,
              controlWindow?.isMiniaturized != true,
              !focusTimer.consolePinned else { return }
        NSApp.setActivationPolicy(.accessory)
    }

    func presentationBecameActive() {
        focusTimer.presentationBecameActive()
    }

    // MARK: - Settings & Controls

    private var onBatteryOnly: Bool {
        hardware && powerPolicy.pluggedIn != true
    }

    private var settings: BreathingSettings {
        let maxBrightness = 0.05 + 0.95 * brightness.value
        let breathPeriod = 4 + 8 * period.value
        let silenceIndex = max(0, min(Self.silenceOptions.count - 1, silencePicker.indexOfSelectedItem))
        let music = MusicSettings(
            preset: .pop,
            strength: strength.value,
            smoothing: 0.04 + 0.96 * smoothing.value,
            silenceDelay: Self.silenceOptions[silenceIndex]
        )
        return BreathingSettings(brightness: maxBrightness, period: breathPeriod, music: music)
    }

    private func restoreControls() {
        guard let savedControls else { return }
        for (key, control) in [
            ("brightness", brightness),
            ("period", period),
            ("strength", strength),
            ("smoothing", smoothing),
        ] {
            if let value = savedControls.object(forKey: key) as? Double, value.isFinite {
                control.value = min(max(value, 0), 1)
            }
        }
        if let delay = savedControls.object(forKey: "silenceIndex") as? Int,
           (0..<Self.silenceOptions.count).contains(delay) {
            silencePicker.selectItem(at: delay)
        }
    }

    private func saveControls() {
        guard let savedControls else { return }
        for (key, control) in [
            ("brightness", brightness),
            ("period", period),
            ("strength", strength),
            ("smoothing", smoothing),
        ] {
            savedControls.set(control.value, forKey: key)
        }
        savedControls.set(silencePicker.indexOfSelectedItem, forKey: "silenceIndex")
    }

    private func updateBrightnessCaption() {
        let percent = Int((100 * (0.05 + 0.95 * brightness.value)).rounded())
        let caption = "最高亮度：\(percent)%"
        if brightnessCaption.stringValue != caption {
            brightnessCaption.stringValue = caption
        }
    }

    @objc private func start() {
        powerSourceChanged()
        beginLighting()
    }

    private func beginLighting() {
        guard !quitting else { return }
        restoreInitialLightingIfAwake()
        islandGate.invalidate()
        coordinator.start(settings)
    }

    @objc private func restore() {
        guard !quitting else { return }
        resumeLightingOnWake = false
        islandGate.invalidate()
        if needsInitialRestore && !coordinator.isEnabled {
            restoreInitialLightingIfAwake()
        } else {
            coordinator.restore()
        }
    }

    @objc private func change() {
        guard !quitting else { return }
        islandGate.invalidate()
        saveControls()
        coordinator.updateSettings(settings)
        update()
    }

    @objc private func quit() {
        LocalTermination.request()
    }

    private func update() {
        updateHealthTimer()
        displayedNotice = coordinator.notice

        let stateText: String = switch coordinator.state {
        case .idle, .released: "系统常亮"
        case .starting: "启动中"
        case .breathing: displayedNotice == nil ? "随音乐律动" : "呼吸中"
        case .failed: "出现错误，已停止"
        }

        let summaryText = coordinator.error.map { "已停止：\($0)" } ?? stateText
        if summary.stringValue != summaryText {
            summary.stringValue = summaryText
        }

        let noteText = displayedNotice ?? "灯效开启后，安静时呼吸，播放音乐时自动律动。"
        if modeNote.stringValue != noteText {
            modeNote.stringValue = noteText
        }

        updateBrightnessCaption()

        startButton.title = onBatteryOnly ? "呼吸" : "开启灯效"
        startButton.bezelColor = coordinator.state == .breathing ? .systemGreen : nil
        startButton.isEnabled = !quitting && !coordinator.isEnabled
        silencePicker.isEnabled = !quitting
        for slider in [brightness, period, strength, smoothing] {
            slider.isEnabled = !quitting
        }

        item.button?.title = focusTimer.menuBarText
        item.button?.setAccessibilityLabel(summaryText)
        item.button?.toolTip = summaryText

        if lastIslandStatus != summaryText {
            lastIslandStatus = summaryText
            islandGate.invalidate()
        }
        focusTimer.setConsole(IslandConsoleState(
            token: islandGate.token,
            timerToken: focusTimer.commandToken,
            page: islandPage,
            enabled: coordinator.isEnabled,
            brightness: Int((100 * (0.05 + 0.95 * brightness.value)).rounded()),
            focusMinutes: focusTimer.focusMinutes,
            restMinutes: focusTimer.restMinutes,
            timerState: focusTimer.stateName
        ))
    }

    // MARK: - Dynamic Island Intent Routing

    private func handleIsland(
        token: String,
        timerToken: String,
        requestID: String,
        actionName: String,
        value: Int
    ) -> Bool {
        guard let action = IslandAction(rawValue: actionName) else { return false }
        let decision = islandGate.check(
            token: token,
            timerToken: timerToken,
            currentTimerToken: focusTimer.commandToken,
            requestID: requestID,
            action: action,
            value: value,
            available: !quitting && focusTimer.consolePinned
        )
        Logger(subsystem: "local.logolight.Study", category: "IslandIntent")
            .notice("Command action=\(actionName, privacy: .public) accepted=\(decision == .accept) duplicate=\(decision == .duplicate)")
        if decision == .duplicate { return true }
        guard decision == .accept else { return false }

        switch action {
        case .page:
            islandPage = value
        case .brightness:
            brightness.value = (Double(value) / 100 - 0.05) / 0.95
            change()
        case .timerStart, .timerResume, .timerPause, .timerStop, .focusMinutes, .restMinutes:
            focusTimer.performIslandAction(action, value: value)
        case .lightStart:
            if !coordinator.isEnabled { start() }
        case .lightStop:
            restore()
        }
        update()
        return true
    }

    // MARK: - Offscreen Render & Bounded Process Smoke

    #if DEBUG
    func renderPreviewPanels(to folder: String) {
        let destination = URL(fileURLWithPath: folder, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 320, height: 600),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.contentViewController = viewController
            brightness.value = (0.8 - 0.05) / 0.95
            update()
            func writePanels(suffix: String) throws {
                for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                    window.appearance = NSAppearance(named: appearance)
                    viewController.view.wantsLayer = true
                    window.appearance?.performAsCurrentDrawingAppearance {
                        viewController.view.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
                    }
                    viewController.view.layoutSubtreeIfNeeded()
                    let document = (viewController.view.subviews.first as? NSScrollView)?.documentView ?? viewController.view
                    document.wantsLayer = true
                    window.appearance?.performAsCurrentDrawingAppearance {
                        document.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
                    }
                    guard let bitmap = document.bitmapImageRepForCachingDisplay(in: document.bounds) else { continue }
                    document.cacheDisplay(in: document.bounds, to: bitmap)
                    if let png = bitmap.representation(using: .png, properties: [:]) {
                        try png.write(to: destination.appendingPathComponent("panel\(suffix)-\(name).png"))
                    }
                }
            }
            try writePanels(suffix: "")
            summary.stringValue = "自动灯效中"
            focusTimer.configurePreviewRunningState()
            try writePanels(suffix: "-running")
            focusTimer.restorePreviewIdleState()
            update()
            window.contentViewController = nil
        } catch {
            print("LOCAL PANEL ERROR: \(error)")
        }
    }
    #endif

    private func runSmokeSuite() async {
        let env = ProcessInfo.processInfo.environment
        guard env["LOGOLIGHT_SMOKE_TEST"] == "1", !hardware else { return }
        guard !focusTimer.consolePinned, !coordinator.isEnabled, focusTimer.stateName == "stopped",
              summary.stringValue == "系统常亮",
              settings.music?.preset == .pop else {
            print("SIMULATION FAIL: unexpected initial state")
            exit(1)
        }
        start()
        for _ in 0..<40 where coordinator.state != .breathing {
            try? await Task.sleep(for: .milliseconds(50))
        }
        guard coordinator.state == .breathing else {
            print("SIMULATION FAIL: simulated lighting did not start")
            exit(1)
        }
        if env["LOGOLIGHT_SMOKE_WINDOW"] == "1" {
            guard await verifyWindowLifecycle() else {
                print("SIMULATION FAIL: native window actions")
                exit(1)
            }
            print("SIMULATION: native control window opens closes and reopens; traffic lights enabled; minimize restores")
        }
        restore()
        for _ in 0..<40 where coordinator.state != .released || coordinator.previewGlow < 0.99 {
            try? await Task.sleep(for: .milliseconds(25))
        }
        guard coordinator.state == .released, coordinator.previewGlow >= 0.99,
              summary.stringValue == "系统常亮" else {
            print("SIMULATION FAIL: system lighting did not return")
            exit(1)
        }
        print("SIMULATION: start/stop verified; requesting clean quit")
        LocalTermination.request()
    }

    private func verifyWindowLifecycle() async -> Bool {
        showPanel()
        guard let window = controlWindow, window.isVisible,
              window.standardWindowButton(.closeButton)?.isEnabled == true,
              window.standardWindowButton(.miniaturizeButton)?.isEnabled == true,
              window.standardWindowButton(.zoomButton)?.isEnabled == true else { return false }
        window.performClose(nil)
        guard !window.isVisible else { return false }
        showPanel()
        guard window.isVisible else { return false }
        window.miniaturize(nil)
        for _ in 0..<30 where !window.isMiniaturized {
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard window.isMiniaturized else { return false }
        showPanel()
        for _ in 0..<30 where window.isMiniaturized {
            try? await Task.sleep(for: .milliseconds(100))
        }
        let ok = !window.isMiniaturized && window.isVisible
        closePanel()
        return ok
    }

    func prepareToQuit() async {
        quitting = true
        islandGate.invalidateSession()
        #if LOGOLIGHT_NATIVE_ACTIVITY
        if #available(macOS 27.3, *) { IslandConsoleIntent.handler = nil }
        #endif
        update()
        focusTimer.shutdown()
        healthTimer?.invalidate()
        await coordinator.finish()
        await focusTimer.finishPresentation()
    }
}

@MainActor
enum LocalTermination {
    static func request() {
        CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) {
            MainActor.assumeIsolated { NSApp.terminate(nil) }
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }
}

private final class FlippedDocumentView: NSView {
    override var isFlipped: Bool { true }
}
