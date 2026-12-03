import Foundation

/// Whether a pane is actually on screen. A pane is visible only when its
/// window is on the active stage, its tab is selected there, and no split
/// zoom hides it. The window layer reports those facts; this type makes the
/// notice decision use one rule everywhere.
public struct PaneVisibility: Equatable, Sendable {
    public let window: WindowVisibility
    public let isSelectedTab: Bool
    public let isSplitVisible: Bool

    public init(
        window: WindowVisibility = .visible,
        isSelectedTab: Bool = true,
        isSplitVisible: Bool = true
    ) {
        self.window = window
        self.isSelectedTab = isSelectedTab
        self.isSplitVisible = isSplitVisible
    }

    public var isVisible: Bool {
        window == .visible && isSelectedTab && isSplitVisible
    }

    public static let visible = PaneVisibility()
    public static let hidden = PaneVisibility(window: .hidden)
    public static let offStage = PaneVisibility(window: .offStage)
    public static let otherTab = PaneVisibility(isSelectedTab: false)
    public static let zoomedAway = PaneVisibility(isSplitVisible: false)
}

/// A command whose command-end mark arrived. `duration` is measured from the
/// output-start mark, as P11.4 does for a command block.
public struct FinishedCommand: Equatable, Sendable {
    public let pane: PaneID
    public let paneTitle: String
    public let duration: TimeInterval
    public let exitCode: Int32?
    public let visibility: PaneVisibility

    public init(
        pane: PaneID,
        paneTitle: String = "",
        duration: TimeInterval,
        exitCode: Int32? = nil,
        visibility: PaneVisibility
    ) {
        self.pane = pane
        self.paneTitle = paneTitle
        self.duration = duration
        self.exitCode = exitCode
        self.visibility = visibility
    }
}

/// A program's explicit notification request, such as the terminal's OSC 9
/// effect. The title and body are untrusted text from the program.
public struct ProgramNotificationRequest: Equatable, Sendable {
    public let pane: PaneID
    public let paneTitle: String
    public let title: String
    public let body: String

    public init(
        pane: PaneID,
        paneTitle: String = "",
        title: String,
        body: String = ""
    ) {
        self.pane = pane
        self.paneTitle = paneTitle
        self.title = title
        self.body = body
    }
}

/// One deliverable notice. The pane ID travels in both the identifier and
/// the user info so activation can focus the exact pane even if a system
/// strips one of them. Reusing the identifier per pane replaces an older
/// notice instead of growing a list.
public struct FinishedNotice: Equatable, Sendable {
    public static let paneKey = "pane"
    public static let identifierPrefix = "davinci.finished."

    public let pane: PaneID
    public let title: String
    public let body: String
    public let isFailure: Bool

    public init(pane: PaneID, title: String, body: String, isFailure: Bool = false) {
        self.pane = pane
        self.title = title
        self.body = body
        self.isFailure = isFailure
    }

    public var identifier: String {
        Self.identifierPrefix + pane.rawValue.uuidString
    }

    public var userInfo: [String: String] {
        [Self.paneKey: pane.rawValue.uuidString]
    }

    public static func paneID(from userInfo: [AnyHashable: Any]) -> PaneID? {
        if let value = userInfo[AnyHashable(paneKey)] {
            if let string = value as? String, let uuid = UUID(uuidString: string) {
                return PaneID(uuid)
            }
            if let uuid = value as? UUID {
                return PaneID(uuid)
            }
        }
        return nil
    }

    public static func paneID(from identifier: String) -> PaneID? {
        guard identifier.hasPrefix(identifierPrefix) else { return nil }
        let raw = String(identifier.dropFirst(identifierPrefix.count))
        guard let uuid = UUID(uuidString: raw) else { return nil }
        return PaneID(uuid)
    }
}

/// Decides which finished work deserves a notice. An automatic notice needs
/// both a command longer than the threshold and a pane the user cannot see.
/// An explicit program request bypasses both conditions because the program
/// asked for it; system permission is still checked before delivery.
public struct FinishedNoticePolicy: Equatable, Sendable {
    public static let defaultThreshold: TimeInterval = 10

    public var automaticThreshold: TimeInterval

    public init(automaticThreshold: TimeInterval = FinishedNoticePolicy.defaultThreshold) {
        if automaticThreshold.isFinite, automaticThreshold >= 0 {
            self.automaticThreshold = automaticThreshold
        } else {
            self.automaticThreshold = FinishedNoticePolicy.defaultThreshold
        }
    }

    public func shouldNotify(_ command: FinishedCommand) -> Bool {
        guard command.duration.isFinite, command.duration > automaticThreshold else {
            return false
        }
        return !command.visibility.isVisible
    }

    public func notice(for command: FinishedCommand) -> FinishedNotice? {
        guard shouldNotify(command) else { return nil }

        let title = Self.cleaned(command.paneTitle, limit: 96)
        let duration = Self.durationText(command.duration)
        let isFailure = command.exitCode.map { $0 != 0 } ?? false
        let body: String
        if isFailure, let code = command.exitCode {
            body = duration.map { "Failed in \($0) · exit \(code)" }
                ?? "Failed · exit \(code)"
        } else {
            body = duration.map { "Finished in \($0)" } ?? "Finished"
        }

        return FinishedNotice(
            pane: command.pane,
            title: title.isEmpty ? "Command finished" : title,
            body: body,
            isFailure: isFailure
        )
    }

    public func notice(for request: ProgramNotificationRequest) -> FinishedNotice {
        let programTitle = Self.cleaned(request.title, limit: 128)
        let paneTitle = Self.cleaned(request.paneTitle, limit: 96)
        let title = !programTitle.isEmpty ? programTitle
            : !paneTitle.isEmpty ? paneTitle
            : "Notification"
        return FinishedNotice(
            pane: request.pane,
            title: title,
            body: Self.cleaned(request.body, limit: 512)
        )
    }

    /// Terminal text is untrusted. Keep one line of printable text and bound
    /// it by grapheme count before it becomes a notification field.
    private static func cleaned(_ text: String, limit: Int) -> String {
        let collapsed = text.split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        var filtered = ""
        for scalar in collapsed.unicodeScalars
        where !CharacterSet.controlCharacters.contains(scalar) {
            filtered.unicodeScalars.append(scalar)
        }
        return String(filtered.prefix(limit))
    }

    private static func durationText(_ seconds: TimeInterval) -> String? {
        guard seconds.isFinite, seconds >= 0 else { return nil }
        if seconds < 1 {
            return "\(Int((seconds * 1000).rounded()))ms"
        }
        if seconds < 60 {
            let tenths = Int((seconds * 10).rounded())
            return "\(tenths / 10).\(tenths % 10)s"
        }
        let whole = Int(seconds.rounded())
        if whole < 3600 {
            return "\(whole / 60)m \(whole % 60)s"
        }
        return "\(whole / 3600)h \((whole % 3600) / 60)m"
    }
}

public enum NotificationPermission: Equatable, Sendable {
    case allowed
    case denied
    case notDetermined

    public var allowsDelivery: Bool { self == .allowed }
}

@MainActor
public protocol NotificationPermissionProviding: AnyObject {
    func permission() async -> NotificationPermission
    func requestPermission() async -> NotificationPermission
}

@MainActor
public protocol FinishedNoticePresenting: AnyObject {
    func present(_ notice: FinishedNotice)
}

/// The app-side notice decision point. It asks the system for permission only
/// when a notice is about to be delivered, so a denied user is never prompted
/// again and an undecided user is asked at the first useful moment.
@MainActor
public final class FinishedNoticeCenter {
    public var policy: FinishedNoticePolicy
    private let permissions: any NotificationPermissionProviding
    private let presenter: any FinishedNoticePresenting
    private let focus: (PaneID) -> Void

    public init(
        policy: FinishedNoticePolicy = FinishedNoticePolicy(),
        permissions: any NotificationPermissionProviding,
        presenter: any FinishedNoticePresenting,
        focus: @escaping (PaneID) -> Void
    ) {
        self.policy = policy
        self.permissions = permissions
        self.presenter = presenter
        self.focus = focus
    }

    @discardableResult
    public func commandFinished(_ command: FinishedCommand) async -> FinishedNotice? {
        guard let notice = policy.notice(for: command) else { return nil }
        return await deliver(notice)
    }

    @discardableResult
    public func programRequested(_ request: ProgramNotificationRequest) async -> FinishedNotice? {
        await deliver(policy.notice(for: request))
    }

    /// Called from a notification response. The identifier carries the pane
    /// too, so a response lacking user info can still focus the right pane.
    @discardableResult
    public func activate(identifier: String, userInfo: [AnyHashable: Any] = [:]) -> PaneID? {
        guard let pane = FinishedNotice.paneID(from: userInfo)
            ?? FinishedNotice.paneID(from: identifier)
        else { return nil }
        focus(pane)
        return pane
    }

    @discardableResult
    public func activate(_ notice: FinishedNotice) -> PaneID {
        focus(notice.pane)
        return notice.pane
    }

    private func deliver(_ notice: FinishedNotice) async -> FinishedNotice? {
        switch await permissions.permission() {
        case .allowed:
            presenter.present(notice)
            return notice
        case .denied:
            return nil
        case .notDetermined:
            guard await permissions.requestPermission() == .allowed else {
                return nil
            }
            presenter.present(notice)
            return notice
        }
    }
}
