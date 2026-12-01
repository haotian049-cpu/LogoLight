import Foundation
import IOKit

/// Read-only clamshell observer on `IOPMrootDomain` so active open-lid lighting
/// suspends immediately if the lid closes.
@MainActor
final class LidObserver {
    /// `kIOPMMessageClamshellStateChange` (`IOPM.h`), not imported directly into Swift.
    private static let clamshellStateChange: UInt32 = 0xE003_4100

    private let onChange: @MainActor () -> Void
    private var port: IONotificationPortRef?
    private var notifier: io_object_t = 0

    init(onChange: @escaping @MainActor () -> Void) {
        self.onChange = onChange
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != IO_OBJECT_NULL, let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        defer { IOObjectRelease(root) }
        IONotificationPortSetDispatchQueue(port, .main)
        // Retained for the app lifetime so the unretained callback context remains valid.
        let result = IOServiceAddInterestNotification(port, root, kIOGeneralInterest, { context, _, type, _ in
            guard type == LidObserver.clamshellStateChange, let context else { return }
            let observer = Unmanaged<LidObserver>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { observer.onChange() }
        }, Unmanaged.passUnretained(self).toOpaque(), &notifier)
        if result == KERN_SUCCESS {
            self.port = port
        } else {
            IONotificationPortDestroy(port)
        }
    }
}
