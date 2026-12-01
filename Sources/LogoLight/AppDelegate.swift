import AppKit
import LogoLightCore
import OSLog

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var menuController: BreathingMenuController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        if let folder = ProcessInfo.processInfo.environment["LOGOLIGHT_RENDER_LOCAL_PANEL"] {
            let preview = BreathingMenuController(hardware: false)
            preview.renderPreviewPanels(to: folder)
            LocalTermination.request()
            return
        }
        #endif

        let policy = LocalLaunchPolicy(environment: ProcessInfo.processInfo.environment)
        Logger(subsystem: "local.logolight.Study", category: "Presentation")
            .notice("Launch policy hardware=\(policy.hardware) startOnPowerConnection=\(policy.startOnPowerConnection)")
        menuController = BreathingMenuController(hardware: policy.hardware, startOnPowerConnection: policy.startOnPowerConnection)
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        menuController?.presentationBecameActive()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        menuController?.showPanel()
        return true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if urls.contains(where: { $0.scheme == "logolight-local" && $0.host == "timer" }) {
            menuController?.showPanel()
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Task {
            await menuController?.prepareToQuit()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
