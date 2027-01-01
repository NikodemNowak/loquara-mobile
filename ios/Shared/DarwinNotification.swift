import Foundation

/// Signals between the processes of the app, its keyboard and its widget. A process receives them as
/// ordinary notifications with the same name after `startReceiving()`.
enum DarwinNotification: String {
    /// The app changed `SharedState`.
    case stateChanged = "io.loquara.mobile.stateChanged"
    /// The keyboard changed the settings file.
    case settingsChanged = "io.loquara.mobile.settingsChanged"
    /// The app runs in the background while it stands by, so it can start without being opened. It checks
    /// for the keyboard's mark, as any app can post this.
    case startRequested = "io.loquara.mobile.startRequested"
    /// The keyboard left something in `DictationOrders`.
    case ordered = "io.loquara.mobile.ordered"
    case keyboardAppeared = "io.loquara.mobile.keyboardAppeared"

    var name: Notification.Name { Notification.Name(rawValue) }

    func post() {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(rawValue as CFString),
            nil,
            nil,
            true
        )
    }

    /// Call once for a process: nothing ever unregisters.
    func startReceiving() {
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            nil,
            { _, _, name, _, _ in
                guard let name else { return }
                NotificationCenter.default.post(name: Notification.Name(name.rawValue as String), object: nil)
            },
            rawValue as CFString,
            nil,
            .deliverImmediately
        )
    }
}

extension NotificationCenter {
    /// Runs the action on the main thread for as long as the returned token is registered.
    func observe(
        _ name: Notification.Name,
        object: Any? = nil,
        action: @escaping @MainActor @Sendable (Notification) -> Void
    ) -> NSObjectProtocol {
        addObserver(forName: name, object: object, queue: .main) { notification in
            // It comes on the main thread and stays there.
            nonisolated(unsafe) let notification = notification
            MainActor.assumeIsolated { action(notification) }
        }
    }
}
