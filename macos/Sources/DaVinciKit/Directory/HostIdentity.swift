import Foundation

/// The names that identify the machine daVinci runs on.
///
/// An OSC 7 report carries the host that produced the path. Only a report for
/// this machine is meaningful to the local workspace, so reports are compared
/// against these aliases. Names are case-insensitive and may omit the local
/// domain; loopback names always mean this host.
public struct HostIdentity: Equatable, Sendable {
    private let names: Set<String>

    public init(hostName: String, extraNames: [String] = []) {
        var names: Set<String> = [
            "",
            "localhost",
            "127.0.0.1",
            "::1",
            "0:0:0:0:0:0:0:1",
            "::ffff:127.0.0.1",
        ]
        for raw in [hostName] + extraNames {
            let normalized = Self.normalize(raw)
            guard !normalized.isEmpty else { continue }
            names.insert(normalized)
            if let short = normalized.split(separator: ".", maxSplits: 1).first {
                names.insert(String(short))
            }
        }
        self.names = names
    }

    /// The identity of the machine this process is running on.
    public static func current() -> HostIdentity {
        HostIdentity(hostName: ProcessInfo.processInfo.hostName)
    }

    /// Whether `host` names this machine. An empty authority is the local
    /// host under the file URL rules.
    public func accepts(_ host: String) -> Bool {
        names.contains(Self.normalize(host))
    }

    static func normalize(_ host: String) -> String {
        var value = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value.hasPrefix("["), value.hasSuffix("]") {
            value = String(value.dropFirst().dropLast())
        }
        while value.hasSuffix(".") {
            value.removeLast()
        }
        return value
    }
}
