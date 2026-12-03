import DaVinciKit
import Foundation
import UserNotifications

@MainActor
private final class FakePermissions: NotificationPermissionProviding {
    var current: NotificationPermission
    var afterRequest: NotificationPermission
    private(set) var requests = 0

    init(
        current: NotificationPermission,
        afterRequest: NotificationPermission = .allowed
    ) {
        self.current = current
        self.afterRequest = afterRequest
    }

    func permission() async -> NotificationPermission {
        current
    }

    func requestPermission() async -> NotificationPermission {
        requests += 1
        current = afterRequest
        return afterRequest
    }
}

@MainActor
private final class RecordingPresenter: FinishedNoticePresenting {
    private(set) var notices: [FinishedNotice] = []

    func present(_ notice: FinishedNotice) {
        notices.append(notice)
    }
}

@MainActor
enum NotificationChecks {
    static func run(_ check: (String, Bool) -> Void) async {
        policyChecks(check)
        explicitChecks(check)
        routingChecks(check)
        systemSettingChecks(check)
        await centerChecks(check)
        await activationChecks(check)
    }

    private static func systemSettingChecks(_ check: (String, Bool) -> Void) {
        check(
            "notices: an undecided user stays undecided before the prompt",
            SystemNotificationDecision.permission(
                authorizationStatus: .notDetermined,
                alertSetting: .notSupported,
                notificationCenterSetting: .notSupported
            ) == .notDetermined
        )
        check(
            "notices: a denied app is never prompted",
            SystemNotificationDecision.permission(
                authorizationStatus: .denied,
                alertSetting: .enabled,
                notificationCenterSetting: .enabled
            ) == .denied
        )

        for (name, status) in [
            ("authorized", UNAuthorizationStatus.authorized),
            ("provisional", UNAuthorizationStatus.provisional),
        ] {
            check(
                "notices: \(name) with alerts on is allowed",
                SystemNotificationDecision.permission(
                    authorizationStatus: status,
                    alertSetting: .enabled,
                    notificationCenterSetting: .disabled
                ) == .allowed
            )
            check(
                "notices: \(name) with only the notification center is allowed",
                SystemNotificationDecision.permission(
                    authorizationStatus: status,
                    alertSetting: .disabled,
                    notificationCenterSetting: .enabled
                ) == .allowed
            )
            check(
                "notices: \(name) with every surface off is denied",
                SystemNotificationDecision.permission(
                    authorizationStatus: status,
                    alertSetting: .disabled,
                    notificationCenterSetting: .disabled
                ) == .denied
            )
        }
    }

    private static func pane(_ value: UInt8) -> PaneID {
        PaneID(UUID(uuid: (value, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, value)))
    }

    private static func command(
        _ value: UInt8 = 1,
        duration: TimeInterval,
        exitCode: Int32? = 0,
        visibility: PaneVisibility = .hidden,
        title: String = "build"
    ) -> FinishedCommand {
        FinishedCommand(
            pane: pane(value),
            paneTitle: title,
            duration: duration,
            exitCode: exitCode,
            visibility: visibility
        )
    }

    private static func policyChecks(_ check: (String, Bool) -> Void) {
        let policy = FinishedNoticePolicy()

        check(
            "notices: a short hidden command stays silent",
            policy.notice(for: command(duration: 9.999)) == nil
        )
        check(
            "notices: exactly ten seconds is not over the line",
            policy.notice(for: command(duration: 10)) == nil
        )
        check(
            "notices: a long hidden command notifies",
            policy.notice(for: command(duration: 10.001)) != nil
        )
        check(
            "notices: a long visible command stays silent",
            policy.notice(
                for: command(duration: 30, visibility: .visible)
            ) == nil
        )

        for visibility in [PaneVisibility.hidden, .offStage, .otherTab, .zoomedAway] {
            check(
                "notices: \(visibility) counts as not visible",
                policy.notice(
                    for: command(duration: 11, visibility: visibility)
                ) != nil
            )
        }

        for duration in [TimeInterval.nan, .infinity, -1] {
            check(
                "notices: invalid duration \(duration) is ignored",
                policy.notice(for: command(duration: duration)) == nil
            )
        }

        let success = policy.notice(for: command(duration: 12.5, exitCode: 0))
        check("notices: success is marked quiet", success?.isFailure == false)
        check(
            "notices: success names the duration",
            success?.body.contains("12.5s") == true
        )

        let failure = policy.notice(for: command(duration: 12.5, exitCode: 7))
        check("notices: failure is marked", failure?.isFailure == true)
        check(
            "notices: failure carries the exit code",
            failure?.body.contains("exit 7") == true
        )

        check(
            "notices: an empty pane title falls back",
            policy.notice(for: command(duration: 11, title: ""))?.title == "Command finished"
        )

        let clamped = FinishedNoticePolicy(automaticThreshold: -1)
        check(
            "notices: an invalid threshold uses the default",
            clamped.automaticThreshold == FinishedNoticePolicy.defaultThreshold
        )
        let custom = FinishedNoticePolicy(automaticThreshold: 2)
        check(
            "notices: a custom threshold is respected",
            custom.notice(for: command(duration: 2)) == nil
                && custom.notice(for: command(duration: 2.5)) != nil
        )
    }

    private static func explicitChecks(_ check: (String, Bool) -> Void) {
        let policy = FinishedNoticePolicy()
        let explicit = ProgramNotificationRequest(
            pane: pane(2),
            paneTitle: "server",
            title: "Build\tfailed\nnow",
            body: "line one\u{1B}[31m\nline two"
        )
        let notice = policy.notice(for: explicit)
        check("notices: explicit request bypasses time and visibility", notice.pane == pane(2))
        check(
            "notices: explicit title is one printable line",
            notice.title == "Build failed now"
        )
        check(
            "notices: explicit body drops control bytes",
            notice.body == "line one[31m line two"
        )

        let untitled = policy.notice(
            for: ProgramNotificationRequest(pane: pane(3), paneTitle: "shell", title: "")
        )
        check("notices: explicit request uses the pane title", untitled.title == "shell")
        let anonymous = policy.notice(
            for: ProgramNotificationRequest(pane: pane(3), title: "")
        )
        check("notices: explicit request has a fallback title", anonymous.title == "Notification")

        let longTitle = String(repeating: "t", count: 5_000)
        let longBody = String(repeating: "b", count: 5_000)
        let bounded = policy.notice(
            for: ProgramNotificationRequest(
                pane: pane(4),
                title: longTitle,
                body: longBody
            )
        )
        check("notices: explicit title is bounded", bounded.title.count == 128)
        check("notices: explicit body is bounded", bounded.body.count == 512)
    }

    private static func routingChecks(_ check: (String, Bool) -> Void) {
        let notice = FinishedNotice(pane: pane(9), title: "done", body: "body")
        check(
            "notices: the identifier names the pane",
            notice.identifier == FinishedNotice.identifierPrefix
                + pane(9).rawValue.uuidString
        )
        check(
            "notices: the identifier routes back to the pane",
            FinishedNotice.paneID(from: notice.identifier) == pane(9)
        )
        check(
            "notices: user info routes back to the pane",
            FinishedNotice.paneID(from: notice.userInfo) == pane(9)
        )
        check(
            "notices: UUID user info routes back to the pane",
            FinishedNotice.paneID(from: [FinishedNotice.paneKey: pane(9).rawValue]) == pane(9)
        )
        check(
            "notices: a missing pane cannot be focused",
            FinishedNotice.paneID(from: [:]) == nil
        )
        check(
            "notices: a malformed pane cannot be focused",
            FinishedNotice.paneID(from: [FinishedNotice.paneKey: "not-a-uuid"]) == nil
        )
        check(
            "notices: a foreign identifier is ignored",
            FinishedNotice.paneID(from: "another.app.\(pane(9).rawValue.uuidString)") == nil
        )

        let second = FinishedNotice(pane: pane(10), title: "done", body: "body")
        check(
            "notices: pane identifiers stay distinct",
            notice.identifier != second.identifier
        )
    }

    private static func centerChecks(_ check: (String, Bool) -> Void) async {
        let finished = command(duration: 11)

        let allowed = FakePermissions(current: .allowed)
        let allowedPresenter = RecordingPresenter()
        let allowedCenter = FinishedNoticeCenter(
            permissions: allowed,
            presenter: allowedPresenter,
            focus: { _ in }
        )
        let delivered = await allowedCenter.commandFinished(finished)
        check("notices: an allowed notice is delivered", delivered != nil)
        check(
            "notices: the presenter receives one notice",
            allowedPresenter.notices.count == 1
        )
        check("notices: an allowed user is not prompted", allowed.requests == 0)

        let denied = FakePermissions(current: .denied)
        let deniedPresenter = RecordingPresenter()
        let deniedCenter = FinishedNoticeCenter(
            permissions: denied,
            presenter: deniedPresenter,
            focus: { _ in }
        )
        check(
            "notices: a denial suppresses the automatic notice",
            await deniedCenter.commandFinished(finished) == nil
        )
        check(
            "notices: a denial suppresses an explicit notice",
            await deniedCenter.programRequested(
                ProgramNotificationRequest(pane: pane(1), title: "hi")
            ) == nil
        )
        check("notices: a denied user is not prompted again", denied.requests == 0)
        check("notices: nothing reaches the presenter", deniedPresenter.notices.isEmpty)

        let undecided = FakePermissions(current: .notDetermined, afterRequest: .allowed)
        let undecidedPresenter = RecordingPresenter()
        let undecidedCenter = FinishedNoticeCenter(
            permissions: undecided,
            presenter: undecidedPresenter,
            focus: { _ in }
        )
        check(
            "notices: an undecided user is asked once",
            await undecidedCenter.commandFinished(finished) != nil
        )
        check("notices: the system is asked once", undecided.requests == 1)
        check(
            "notices: a granted request delivers",
            undecidedPresenter.notices.count == 1
        )

        let refused = FakePermissions(current: .notDetermined, afterRequest: .denied)
        let refusedPresenter = RecordingPresenter()
        let refusedCenter = FinishedNoticeCenter(
            permissions: refused,
            presenter: refusedPresenter,
            focus: { _ in }
        )
        check(
            "notices: a refused request suppresses delivery",
            await refusedCenter.commandFinished(finished) == nil
        )
        check("notices: a refused request asks once", refused.requests == 1)
        check("notices: a refused request draws nothing", refusedPresenter.notices.isEmpty)
    }

    private static func activationChecks(_ check: (String, Bool) -> Void) async {
        var focused: [PaneID] = []
        let center = FinishedNoticeCenter(
            permissions: FakePermissions(current: .allowed),
            presenter: RecordingPresenter(),
            focus: { focused.append($0) }
        )

        let first = FinishedNotice(pane: pane(20), title: "one", body: "")
        let second = FinishedNotice(pane: pane(21), title: "two", body: "")

        check(
            "notices: activation focuses the notice pane",
            center.activate(first) == pane(20)
        )
        check(
            "notices: activation keeps the exact pane",
            focused == [pane(20)]
        )
        check(
            "notices: a second pane is not confused with the first",
            center.activate(second) == pane(21) && focused.last == pane(21)
        )

        check(
            "notices: identifier activation focuses the exact pane",
            center.activate(identifier: first.identifier) == pane(20)
        )
        check(
            "notices: user info wins when both are present",
            center.activate(
                identifier: second.identifier,
                userInfo: first.userInfo
            ) == pane(20)
        )
        check(
            "notices: unknown activation does nothing",
            center.activate(identifier: "unknown") == nil && focused.count == 4
        )
    }
}
