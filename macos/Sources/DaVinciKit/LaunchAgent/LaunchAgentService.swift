import ServiceManagement

public enum LaunchAgentServiceStatus: Equatable, Sendable {
    case enabled
    case requiresApproval
    case notRegistered
    case notFound
    case unknown
}

/// The launchd operations the controller needs. Tests use a scripted service
/// so registration paths never touch the current user's login items. The
/// controller runs this off the main thread; a service instance is used by one
/// serial queue at a time.
public protocol LaunchAgentService: AnyObject, Sendable {
    func status() -> LaunchAgentServiceStatus
    func register() throws
    func unregister() throws
}

public final class SMAppServiceLaunchAgent: LaunchAgentService, @unchecked Sendable {
    private let service: SMAppService

    public init(plistName: String) {
        service = SMAppService.agent(plistName: plistName)
    }

    public func status() -> LaunchAgentServiceStatus {
        switch service.status {
        case .enabled: .enabled
        case .requiresApproval: .requiresApproval
        case .notRegistered: .notRegistered
        case .notFound: .notFound
        @unknown default: .unknown
        }
    }

    public func register() throws {
        try service.register()
    }

    public func unregister() throws {
        try service.unregister()
    }
}
