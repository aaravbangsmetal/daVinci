import Foundation

/// A validated destination for the system SSH client.
///
/// The app never builds a shell command: the raw text is handed to
/// `/usr/bin/ssh` as one argument. Parsing here only rejects values that could
/// be read as an option or that cannot be a destination at all.
public struct MachineHost: Hashable, Sendable, Comparable, CustomStringConvertible {
    /// The login account, when the user typed `user@host`.
    public let user: String?
    /// The host name or address without the user and optional port.
    public let address: String
    /// The port typed after `:`, when present.
    public let port: UInt16?
    /// Exactly what the user typed, used in titles and stored layout.
    public let rawValue: String

    public init?(rawValue: String) {
        let bytes = Array(rawValue.utf8)
        guard (1...255).contains(bytes.count) else { return nil }
        guard bytes[0] != UInt8(ascii: "-") else { return nil }
        guard !rawValue.contains("/") else { return nil }
        guard !bytes.contains(where: { $0 <= 0x20 || $0 == 0x7f }) else { return nil }

        var remainder = rawValue
        var parsed_user: String?
        if let at = remainder.lastIndex(of: "@") {
            let candidate = String(remainder[..<at])
            let after = String(remainder[remainder.index(after: at)...])
            guard !candidate.isEmpty, !candidate.contains("@"), !after.isEmpty else { return nil }
            parsed_user = candidate
            remainder = after
        }

        var parsed_address = remainder
        var parsed_port: UInt16?
        if remainder.hasPrefix("[") {
            guard let close = remainder.firstIndex(of: "]") else { return nil }
            parsed_address = String(remainder[remainder.index(after: remainder.startIndex)..<close])
            let tail = remainder[remainder.index(after: close)...]
            guard !parsed_address.isEmpty, parsed_address.contains(":") else { return nil }
            if !tail.isEmpty {
                guard tail.first == ":" else { return nil }
                guard let value = UInt16(tail.dropFirst()), value > 0 else { return nil }
                parsed_port = value
            }
        } else if let colon = remainder.lastIndex(of: ":") {
            guard let value = UInt16(remainder[remainder.index(after: colon)...]), value > 0 else {
                return nil
            }
            let host = String(remainder[..<colon])
            guard !host.isEmpty, !host.contains(":") else { return nil }
            parsed_address = host
            parsed_port = value
        }

        guard !parsed_address.isEmpty else { return nil }
        guard !parsed_address.contains("@") else { return nil }
        guard !parsed_address.contains("[") && !parsed_address.contains("]") else { return nil }
        guard !parsed_address.hasPrefix("-") else { return nil }

        self.user = parsed_user
        self.address = parsed_address
        self.port = parsed_port
        self.rawValue = rawValue
    }

    public var description: String { rawValue }

    /// What a window title and the Finder show. The address alone avoids
    /// repeating the account in every window title.
    public var displayName: String { address }

    /// The destination as one SSH argument. The port is separate so it can
    /// become `-p`, never a colon the transport could read as part of a host.
    /// IPv6 literals keep their brackets because SSH needs them there.
    public var sshDestination: String {
        let host = address.contains(":") ? "[\(address)]" : address
        guard let user else { return host }
        return "\(user)@\(host)"
    }

    public static func < (lhs: MachineHost, rhs: MachineHost) -> Bool {
        lhs.rawValue.localizedStandardCompare(rhs.rawValue) == .orderedAscending
    }

    /// A typed Finder query is only offered as a connection when it looks like
    /// a destination. A bare word is a search, not a host.
    public static func candidate(from query: String) -> MachineHost? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed == query, !trimmed.isEmpty else { return nil }
        guard trimmed.contains("@") || trimmed.contains(".") || trimmed.contains(":") else {
            return nil
        }
        return MachineHost(rawValue: trimmed)
    }
}

extension MachineHost {
    /// A display hint only. SSH aliases may hide the real destination, so
    /// never use this for routing, connection status, or trust decisions.
    public var sidebarSymbol: String {
        let host = address.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        if host == "localhost" || host == "::1" || host == "127.0.0.1" { return "macbook.gen2" }

        // Match complete DNS labels, not lookalikes or names in the login.
        if Self.cloudDomains.contains(where: { host == $0 || host.hasSuffix("." + $0) }) {
            return "cloud"
        }

        let name = host.prefix { $0 != "." && $0 != "%" }
        let words = name.split { $0 == "-" || $0 == "_" }
        for word in words {
            switch word {
            case "instabox", "cloud", "vps", "ec2", "aws", "azure", "gcp", "droplet",
                 "digitalocean", "linode", "hetzner", "vultr", "codespaces", "gitpod":
                return "cloud"
            case "macbook", "macbookpro", "macbookair", "laptop", "notebook":
                return "laptopcomputer"
            case "macmini": return "macmini"
            case "imac", "desktop", "workstation": return "desktopcomputer"
            case "iphone": return "iphone"
            case "ipad": return "ipad"
            case "nas", "synology", "qnap", "truenas": return "externaldrive"
            case "router", "openwrt", "gateway": return "wifi.router"
            case "raspberrypi", "rpi": return "cpu"
            case "docker", "container", "podman": return "shippingbox"
            case "vm", "vagrant", "multipass": return "square.stack.3d.up"
            case "server", "srv", "proxmox": return "server.rack"
            default: continue
            }
        }
        if host.hasSuffix(".local") || host.hasSuffix(".lan") || host.hasSuffix(".ts.net") {
            return "network"
        }
        return "globe"
    }

    private static let cloudDomains = [
        "amazonaws.com", "amazonaws.com.cn", "cloudapp.azure.com", "cloudapp.net",
        "googleusercontent.com", "cloudworkstations.dev", "github.dev", "gitpod.io",
        "gitpod.cloud", "digitalocean.com", "linodeusercontent.com", "vultrusercontent.com",
        "hetzner.cloud", "fly.dev", "runpod.io", "vast.ai", "oraclecloud.com"
    ]
}
