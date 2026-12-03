import Foundation

/// One web origin, normalized so a site cannot slip past its own grants with
/// case, a trailing dot or an explicit default port.
public struct BrowserOrigin: Hashable, Sendable {
    public let scheme: String
    public let host: String
    public let port: Int?

    public init(scheme: String, host: String, port: Int? = nil) {
        let scheme = scheme.lowercased()
        var host = host.lowercased()
        if host.hasPrefix("["), host.hasSuffix("]") {
            host.removeFirst()
            host.removeLast()
        }
        while host.hasSuffix(".") {
            host.removeLast()
        }
        let defaultPort = scheme == "http" ? 80 : (scheme == "https" ? 443 : nil)

        self.scheme = scheme
        self.host = host
        self.port = port == defaultPort ? nil : port
    }

    public init?(url: URL) {
        guard let scheme = url.scheme, let host = url.host, !host.isEmpty else {
            return nil
        }
        self.init(scheme: scheme, host: host, port: url.port)
    }

    public var displayName: String {
        guard let port else { return "\(scheme)://\(host)" }
        return "\(scheme)://\(host):\(port)"
    }
}

public enum BrowserPermission: String, CaseIterable, Sendable {
    case camera
    case microphone
    case location

    /// Location stays unavailable: macOS WebKit has no public per-site
    /// geolocation callback, so the app cannot offer a scoped grant.
    public var canGrant: Bool {
        self != .location
    }
}

public enum BrowserPermissionDecision: Equatable, Sendable {
    case deny
    case grant
}

/// Remembered grants for one app session, keyed by origin and permission.
///
/// A new origin starts denied. Camera and microphone can be granted for one
/// origin at a time; granting one does not grant the other. Location is never
/// granted and needs no usage description in the app bundle.
public struct BrowserPermissionStore: Equatable, Sendable {
    private var grants: [BrowserOrigin: Set<BrowserPermission>] = [:]

    public init() {}

    public var grantedOriginCount: Int {
        grants.count
    }

    @discardableResult
    public mutating func grant(_ permission: BrowserPermission, at origin: BrowserOrigin) -> Bool {
        guard permission.canGrant else { return false }
        grants[origin, default: []].insert(permission)
        return true
    }

    public mutating func revoke(_ permission: BrowserPermission, at origin: BrowserOrigin) {
        grants[origin]?.remove(permission)
        if grants[origin]?.isEmpty == true {
            grants.removeValue(forKey: origin)
        }
    }

    public func decision(
        for permission: BrowserPermission,
        at origin: BrowserOrigin
    ) -> BrowserPermissionDecision {
        guard permission.canGrant,
              grants[origin]?.contains(permission) == true
        else {
            return .deny
        }
        return .grant
    }

    public func isGranted(_ permission: BrowserPermission, at origin: BrowserOrigin) -> Bool {
        decision(for: permission, at: origin) == .grant
    }

    public mutating func reset(_ origin: BrowserOrigin) {
        grants.removeValue(forKey: origin)
    }

    public mutating func reset() {
        grants.removeAll()
    }
}
