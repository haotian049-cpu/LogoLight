import AppKit
import LogoLightCore

// A second ordinary launch activates the existing instance rather than fighting over hardware or Live Activities.
let localEnvironment = ProcessInfo.processInfo.environment
if !LocalLaunchPolicy.isolationFlags.contains(where: { localEnvironment[$0] != nil }),
   !CommandLine.arguments.contains("--lid-guard"),
   let bundleID = Bundle.main.bundleIdentifier,
   let existing = NSWorkspace.shared.runningApplications.first(where: {
       $0.bundleIdentifier == bundleID && $0.processIdentifier != ProcessInfo.processInfo.processIdentifier
   }) {
    existing.activate(options: [.activateAllWindows])
    exit(0)
}

// Closed-lid mode is intentionally disabled.
if CommandLine.arguments.contains("--lid-guard") {
    print("Closed-lid mode is disabled.")
    exit(2)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
if localEnvironment["LOGOLIGHT_SMOKE_WINDOW"] == "1" {
    app.setActivationPolicy(.regular)
} else {
    app.setActivationPolicy(.accessory)
}

// Route SIGTERM / SIGINT / SIGHUP through AppKit termination so lighting is restored cleanly on exit.
let signalSources = [SIGTERM, SIGINT, SIGHUP].map { number in
    signal(number, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
    source.setEventHandler { MainActor.assumeIsolated { LocalTermination.request() } }
    source.resume()
    return source
}

app.run()
