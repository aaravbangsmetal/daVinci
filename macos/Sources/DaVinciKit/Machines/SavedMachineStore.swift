import Foundation

/// An SSH machine the user added. Only connection facts are kept: no
/// passwords, passphrases or key contents, just the key file's path.
public struct SavedMachine: Equatable, Sendable {
    public let host: MachineHost
    /// Path to a private key passed to the system SSH client. `nil` leaves
    /// key choice to `~/.ssh/config` and the agent.
    public let identityFile: String?

    public init(host: MachineHost, identityFile: String? = nil) {
        self.host = host
        self.identityFile = identityFile
    }

    /// Builds a host from the sheet's separate fields. The values go through
    /// the same validation as a typed `user@host:port`, and the destination
    /// must also be one argument the SSH transport accepts.
    public static func make(
        address: String,
        user: String,
        port: String,
        identityFile: String
    ) -> SavedMachine? {
        let address = address.trimmingCharacters(in: .whitespaces)
        let user = user.trimmingCharacters(in: .whitespaces)
        let port = port.trimmingCharacters(in: .whitespaces)
        let identity = identityFile.trimmingCharacters(in: .whitespaces)
        guard !address.isEmpty else { return nil }

        var raw = address.contains(":") ? "[\(address)]" : address
        if !user.isEmpty { raw = "\(user)@\(raw)" }
        if !port.isEmpty {
            guard let value = UInt16(port), value > 0 else { return nil }
            if value != 22 { raw += ":\(value)" }
        }
        guard let host = MachineHost(rawValue: raw),
              RemoteSSHHost(host.sshDestination) != nil
        else { return nil }
        if !identity.isEmpty {
            guard identity.hasPrefix("/") || identity.hasPrefix("~/"),
                  !identity.contains("\n"), !identity.contains("\"")
            else { return nil }
        }
        return SavedMachine(host: host, identityFile: identity.isEmpty ? nil : identity)
    }
}

/// Reads and writes `machines.toml` beside `config.toml`.
///
/// The file is a list of `[[host]]` tables with `address`, `user`, `port` and
/// `identity` keys. It is separate from `config.toml` so a host list never
/// makes the settings file fail to parse, and a hand edit to either survives.
/// Unknown keys and malformed entries are skipped, not repaired.
public enum SavedMachineStore {
    public static let fileName = "machines.toml"

    public static func defaultURL(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        ConfigFile.defaultURL(environment: environment)
            .deletingLastPathComponent()
            .appendingPathComponent(fileName)
    }

    public static func load(from url: URL = defaultURL()) -> [SavedMachine] {
        guard let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8)
        else { return [] }
        return parse(text)
    }

    public static func parse(_ text: String) -> [SavedMachine] {
        var result: [SavedMachine] = []
        var fields: [String: String]?

        func flush() {
            guard let current = fields else { return }
            if let machine = SavedMachine.make(
                address: current["address"] ?? "",
                user: current["user"] ?? "",
                port: current["port"] ?? "",
                identityFile: current["identity"] ?? ""
            ), !result.contains(where: { $0.host == machine.host }) {
                result.append(machine)
            }
        }

        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line == "[[host]]" {
                flush()
                fields = [:]
                continue
            }
            guard fields != nil, let equals = line.firstIndex(of: "=") else { continue }
            let key = line[..<equals].trimmingCharacters(in: .whitespaces)
            var value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") {
                value = String(value.dropFirst().dropLast())
                    .replacingOccurrences(of: "\\\\", with: "\\")
            }
            fields?[key] = value
        }
        flush()
        return result
    }

    public static func render(_ machines: [SavedMachine]) -> String {
        var text = "# SSH machines added from the daVinci title bar.\n"
        for machine in machines {
            let host = machine.host
            text += "\n[[host]]\n"
            text += "address = \(ConfigEdit.quote(host.address))\n"
            if let user = host.user { text += "user = \(ConfigEdit.quote(user))\n" }
            if let port = host.port { text += "port = \(port)\n" }
            if let identity = machine.identityFile {
                text += "identity = \(ConfigEdit.quote(identity))\n"
            }
        }
        return text
    }

    /// Adds or replaces the entry for the same host and writes atomically.
    @discardableResult
    public static func save(_ machine: SavedMachine, to url: URL = defaultURL()) -> Bool {
        var machines = load(from: url).filter { $0.host != machine.host }
        machines.append(machine)
        do {
            try ConfigFile.write(Data(render(machines).utf8), to: url)
            return true
        } catch {
            return false
        }
    }
}
