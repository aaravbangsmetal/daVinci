import Foundation
@preconcurrency import UserNotifications

/// The pure mapping from the system's authorization and presentation settings
/// to this app's three-state answer. It is separate from
/// `UNUserNotificationCenter` so every combination is testable and so the
/// undecided case cannot be mistaken for a denial before the first prompt.
public enum SystemNotificationDecision {
    public static func permission(
        authorizationStatus: UNAuthorizationStatus,
        alertSetting: UNNotificationSetting,
        notificationCenterSetting: UNNotificationSetting
    ) -> NotificationPermission {
        switch authorizationStatus {
        case .notDetermined:
            // Every surface reads as disabled until the user answers. Treating
            // that as a denial would stop the first useful notice from ever
            // showing the system prompt.
            return .notDetermined
        case .denied:
            return .denied
        case .authorized, .provisional, .ephemeral:
            // We post an alert and never set a badge, so only the surfaces we
            // actually use decide whether delivery is still wanted.
            let visible = alertSetting == .enabled
                || notificationCenterSetting == .enabled
            return visible ? .allowed : .denied
        @unknown default:
            return .denied
        }
    }
}

/// Reads the authorization and delivery settings the user chose in System
/// Settings. The app never bypasses a denial or asks again after a decision.
@MainActor
public final class SystemNotificationPermission: NotificationPermissionProviding {
    private let center: UNUserNotificationCenter

    public init(center: UNUserNotificationCenter = .current()) {
        self.center = center
    }

    public func permission() async -> NotificationPermission {
        let settings = await center.notificationSettings()
        return SystemNotificationDecision.permission(
            authorizationStatus: settings.authorizationStatus,
            alertSetting: settings.alertSetting,
            notificationCenterSetting: settings.notificationCenterSetting
        )
    }

    public func requestPermission() async -> NotificationPermission {
        do {
            _ = try await center.requestAuthorization(options: [.alert])
        } catch {
            return .denied
        }
        return await permission()
    }
}

/// Posts a finished notice to Notification Center and routes a click back to
/// the exact pane. The identifier is pane-specific, so a newer notice for the
/// same pane replaces the old one rather than accumulating an inbox.
@MainActor
public final class SystemFinishedNoticePresenter: NSObject, FinishedNoticePresenting,
    UNUserNotificationCenterDelegate {
    private let center: UNUserNotificationCenter
    private let onActivate: (PaneID) -> Void

    public init(
        center: UNUserNotificationCenter = .current(),
        onActivate: @escaping (PaneID) -> Void
    ) {
        self.center = center
        self.onActivate = onActivate
        super.init()
        center.delegate = self
    }

    public func present(_ notice: FinishedNotice) {
        let content = UNMutableNotificationContent()
        content.title = notice.title
        content.body = notice.body
        content.userInfo = notice.userInfo
        content.threadIdentifier = notice.pane.rawValue.uuidString
        content.badge = nil

        let request = UNNotificationRequest(
            identifier: notice.identifier,
            content: content,
            trigger: nil
        )
        center.add(request)
    }

    /// A command can finish in a background tab while the app is active.
    /// Show the banner without adding a persistent list entry or sound.
    nonisolated public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner]
    }

    nonisolated public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else {
            return
        }
        let request = response.notification.request
        let pane = FinishedNotice.paneID(from: request.content.userInfo)
            ?? FinishedNotice.paneID(from: request.identifier)
        guard let pane else { return }
        await MainActor.run {
            self.onActivate(pane)
        }
    }
}
