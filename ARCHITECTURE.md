# Architecture

LogoLight is a native macOS menu bar utility built in Swift 6 (`@MainActor` strict concurrency) on top of Ark0N's MIT-licensed `CoreBrightness` hardware driver.

## Module Layout

### 1. `Sources/LogoLightCore` — Pure Domain & Hardware Driver (No UI)
- **Hardware Output (`LightEmitter.swift`, `LogoStatusReader.swift`, `LogoController.swift`, `LogoEffect.swift`)**:
  - Talks dynamically to `CoreBrightness.framework` (`BrightnessSystemClient`) with zero root privileges or helper daemons.
  - Fits fades to the measured critically damped hardware curve (`FadeCurve`) and keeps the keyboard backlight steady during logo Blank transitions.
  - `CheckedBreathingService` (`BreathingSession.swift`) enforces an explicit write allowlist (`LEBacklightMode`, `LEPWMFactorFadeDuration`, `DisplayLogicalState`) and forbids lid/display overrides or privilege fallbacks (`DeniedAdminShell`, `DeniedSudo`).
- **On-Device Audio Analysis (`SystemAudioLevel.swift`, `AudioFeatureMeter.swift`, `SoundLevel.swift`, `MusicResponse.swift`)**:
  - Uses macOS 14.2+ Core Audio Process Taps to compute transient RMS, low-band (<180 Hz), and mid-band (180–4000 Hz) envelopes in memory without touching the microphone or persisting audio.
  - `MusicResponse` drives Pop contrast and debounces sustained silence (3/5/10 s) into smooth breathing, resuming automatically after 60 ms of audible playback.
- **Lighting & Power Arbitration (`BreathingSession.swift`, `LocalLaunchPolicy.swift`, `Battery.swift`, `CodemanLoan.swift`)**:
  - `LightingCoordinator` serializes effect start, restoration and sleep transitions. At launch it recovers native lighting, including the disabled mode that older builds could leave behind.
  - `LightingPowerPolicy` records the power source at launch and starts adaptive lighting on a later connection. Unplugging restores native lighting. Manual activation uses the same adaptive lighting on either power source.
- **Focus Timer & Live Activity Projection (`FocusSession.swift`, `FocusNotice.swift`, `FocusActivity.swift`, `IslandConsole.swift`)**:
  - `FocusSession` owns a single monotonic deadline (default 60 min focus / 10 min break, waiting for confirmation before starting a new round).
  - `FocusActivityPresenter` serializes ActivityKit lifecycle calls, and `IslandCommandGate` validates epoch/view/timer tokens and deduplicates `LiveActivityIntent` requests.

### 2. `Sources/LogoLight` — Menu Bar App & System Adapters
- `main.swift` & `AppDelegate.swift`: Single-instance guard, signal-safe AppKit shutdown (`SIGTERM`/`SIGINT`/`SIGHUP`), accessory menu-bar policy when idle, and debug panel renderer (`LOGOLIGHT_RENDER_LOCAL_PANEL`).
- `BreathingMenuController.swift`: Owns the `NSStatusItem`, `LogoLight 控制台` `NSWindow`, power/sleep/lid observers (`LidObserver`), 250 ms active hardware interlock health check, and Dynamic Island intent dispatch.
- `FocusTimerController.swift`, `FocusNotifications.swift`, `NativeFocusActivity.swift`: Binds the canonical `FocusSession` to the window UI, `UNUserNotificationCenter` boundary alerts, and optional macOS 27.3+ `ActivityKit`.
- `LogoSlider.swift` & `SimulatedLogo.swift`: Custom non-blocking AppKit slider and wall-clock hardware simulator (`LOGOLIGHT_SIMULATE=1`).

### 3. `LiveActivity/` — Optional macOS 27.3+ Dynamic Island Extension
- `FocusWidget.swift`: Sandboxed WidgetKit extension rendering compact circular progress (`RemainingRing`), 44 pt countdown, timer/lamp controls, and an expandable adjustment section via `IslandConsoleIntent`. Never links audio or hardware frameworks.

### 4. `Sources/LogoLightTests` — Self-Contained Test Suite
- Executable target (`swift run LogoLightTests`) using `Harness.swift`, `FakeDaemon`, and `SimulatedMac` so all hardware curves, audio envelopes, power policies, timer boundaries, and Dynamic Island gates run deterministically with Command Line Tools alone.
