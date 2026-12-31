import Foundation
import UserNotifications

/// Collects notification interruptions for the host app's own notifications:
/// an arrival (`received`), then exactly one outcome: `opened` when tapped, or
/// `ignored` after `ignoredThresholdMs` without a response.
///
/// Privacy: timing and outcome only, never title or body.
///
/// iOS reports an arrival only for a notification delivered while the app is in
/// the foreground (`willPresent`). A notification delivered in the background
/// and tapped later is not reported: an `opened` without its arrival would break
/// the one-arrival-one-outcome rule.
///
/// By default the collector does **not** touch `UNUserNotificationCenter`; the
/// host reports its notifications through `noteDelivered` and `noteOpened`. With
/// `BehaviorConfig.installNotificationDelegate` it installs itself as the
/// delegate, forwards every callback to the delegate it replaced, and puts that
/// delegate back when it stops.
///
/// Main thread only.
class NotificationCollector: NSObject {
    private var config: BehaviorConfig
    private var eventHandler: ((BehaviorEvent) -> Void)?

    /// Notifications waiting for an outcome, oldest first in `pendingOrder`.
    private var pendingIgnored: [String: DispatchWorkItem] = [:]
    private var pendingOrder: [String] = []
    private let pendingCapacity = 100

    private var isMonitoring = false
    private var installedDelegate = false
    /// The delegate this collector replaced, forwarded to and restored on stop.
    private weak var previousDelegate: UNUserNotificationCenterDelegate?

    /// How long an un-tapped notification waits before it is reported as ignored.
    let ignoredThresholdMs: Double

    init(config: BehaviorConfig, ignoredThresholdMs: Double = 30_000) {
        self.config = config
        self.ignoredThresholdMs = ignoredThresholdMs
        super.init()
    }

    func setEventHandler(_ handler: @escaping (BehaviorEvent) -> Void) {
        self.eventHandler = handler
    }

    func updateConfig(_ newConfig: BehaviorConfig) {
        config = newConfig
        if !newConfig.enableAttentionSignals { clearPending() }
        if isMonitoring { applyDelegate() }
    }

    func startMonitoring() {
        isMonitoring = true
        applyDelegate()
    }

    func dispose() {
        isMonitoring = false
        restoreDelegate()
        clearPending()
    }

    /// A notification was delivered. Reports `received` and arms the ignored
    /// timer. A second delivery of an id still waiting for its outcome is not a
    /// second arrival.
    func noteDelivered(id: String) {
        guard config.enableAttentionSignals, pendingIgnored[id] == nil else { return }
        if pendingOrder.count >= pendingCapacity {
            _ = takePending(pendingOrder[0])
        }
        let task = DispatchWorkItem { [weak self] in
            guard let self = self, self.takePending(id) else { return }
            self.emit(action: "ignored")
        }
        pendingIgnored[id] = task
        pendingOrder.append(id)
        emit(action: "received")
        DispatchQueue.main.asyncAfter(deadline: .now() + ignoredThresholdMs / 1_000, execute: task)
    }

    /// The person tapped a notification. Reports `opened`, only for a
    /// notification whose arrival was reported.
    func noteOpened(id: String) {
        guard takePending(id) else { return }
        emit(action: "opened")
    }

    /// Stop waiting for `id`. Returns `false` when it was not waiting.
    private func takePending(_ id: String) -> Bool {
        guard let task = pendingIgnored.removeValue(forKey: id) else { return false }
        task.cancel()
        pendingOrder.removeAll { $0 == id }
        return true
    }

    private func clearPending() {
        pendingIgnored.values.forEach { $0.cancel() }
        pendingIgnored.removeAll()
        pendingOrder.removeAll()
    }

    private func emit(action: String) {
        eventHandler?(BehaviorEvent(
            sessionId: "current",
            eventType: "notification",
            metrics: ["action": action]
        ))
    }

    private func applyDelegate() {
        if config.enableAttentionSignals && config.installNotificationDelegate {
            installDelegate()
        } else {
            restoreDelegate()
        }
    }

    private func installDelegate() {
        guard !installedDelegate else { return }
        let center = UNUserNotificationCenter.current()
        previousDelegate = center.delegate
        center.delegate = self
        installedDelegate = true
    }

    private func restoreDelegate() {
        guard installedDelegate else { return }
        let center = UNUserNotificationCenter.current()
        // A delegate set after this one is the host's choice: leave it.
        if center.delegate === self { center.delegate = previousDelegate }
        previousDelegate = nil
        installedDelegate = false
    }
}

// MARK: - UNUserNotificationCenterDelegate

extension NotificationCollector: UNUserNotificationCenterDelegate {
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        noteDelivered(id: notification.request.identifier)
        // The presentation is the host's choice. Without a previous delegate
        // that answers, keep the system default: nothing shown in the foreground.
        if let forward = previousDelegate?.userNotificationCenter(_:willPresent:withCompletionHandler:) {
            forward(center, notification, completionHandler)
        } else {
            completionHandler([])
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        noteOpened(id: response.notification.request.identifier)
        if let forward = previousDelegate?.userNotificationCenter(_:didReceive:withCompletionHandler:) {
            forward(center, response, completionHandler)
        } else {
            completionHandler()
        }
    }

    @available(iOS 12.0, *)
    func userNotificationCenter(_ center: UNUserNotificationCenter, openSettingsFor notification: UNNotification?) {
        previousDelegate?.userNotificationCenter?(center, openSettingsFor: notification)
    }
}
