import AppKit
import Foundation
import IOKit.pwr_mgt

/// Prevents Mac display sleep while an iPhone is connected (when enabled),
/// and triggers safety release callbacks on sleep, screen lock, or app termination.
@MainActor
final class SleepAndSystemMonitor {
    private var assertionID: IOPMAssertionID = 0
    private var hasAssertion = false
    private var observers: [NSObjectProtocol] = []
    private var distObservers: [NSObjectProtocol] = []

    init(onForceRelease: @escaping @Sendable () -> Void) {
        let wsCenter = NSWorkspace.shared.notificationCenter
        observers.append(
            wsCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in
                onForceRelease()
            }
        )
        observers.append(
            wsCenter.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { _ in
                onForceRelease()
            }
        )
        observers.append(
            NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
                onForceRelease()
            }
        )
        distObservers.append(
            DistributedNotificationCenter.default().addObserver(
                forName: NSNotification.Name("com.apple.screenIsLocked"),
                object: nil,
                queue: .main
            ) { _ in
                onForceRelease()
            }
        )
    }

    func setPreventSleep(_ shouldPrevent: Bool) {
        if shouldPrevent && !hasAssertion {
            let reason = "ThumbPad active iPhone trackpad session" as CFString
            var id: IOPMAssertionID = 0
            let status = IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                reason,
                &id
            )
            if status == kIOReturnSuccess {
                assertionID = id
                hasAssertion = true
            }
        } else if !shouldPrevent && hasAssertion {
            IOPMAssertionRelease(assertionID)
            assertionID = 0
            hasAssertion = false
        }
    }

    func cleanup() {
        setPreventSleep(false)
        for obs in observers {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            NotificationCenter.default.removeObserver(obs)
        }
        for obs in distObservers {
            DistributedNotificationCenter.default().removeObserver(obs)
        }
        observers.removeAll()
        distObservers.removeAll()
    }
}
