import Darwin
import Foundation

/// One harness row in Settings › Agents and `setup.status`. The names come
/// from the config's `agents.<name>.command` keys, so a configured agent adds
/// a row without another list in code.
public struct HarnessStatus: Equatable, Sendable, Identifiable {
    public let name: String
    public let installed: Bool
    public let configured: Bool
    public let skillInstalled: Bool

    public init(name: String, installed: Bool, configured: Bool, skillInstalled: Bool) {
        self.name = name
        self.installed = installed
        self.configured = configured
        self.skillInstalled = skillInstalled
    }

    public var id: String { name }

    /// The harness's product name when the CLI knows it; otherwise its key.
    public var title: String {
        switch name {
        case "claude": "Claude Code"
        case "codex": "Codex"
        case "opencode": "opencode"
        default: name
        }
    }

    public var detail: String {
        guard installed else { return "Not installed" }
        if configured && skillInstalled { return "Installed and configured" }
        if configured { return "Installed; skill not copied" }
        return "Installed; not set up"
    }
}

/// What Settings › Agents and `setup.status` report: whether the app endpoint
/// answers, and which configured harnesses are installed and already point at
/// daVinci's MCP server and skill.
public struct SetupStatus: Equatable, Sendable {
    public let endpointUp: Bool
    public let socketPath: String
    public let harnesses: [HarnessStatus]

    public static let empty = SetupStatus(endpointUp: false, socketPath: "", harnesses: [])

    public init(endpointUp: Bool, socketPath: String, harnesses: [HarnessStatus]) {
        self.endpointUp = endpointUp
        self.socketPath = socketPath
        self.harnesses = harnesses
    }

    public var endpointDetail: String {
        endpointUp
            ? "Running. Agents can drive daVinci now."
            : "Not running. Open daVinci with agent.endpoint on."
    }

    public var jsonValue: JSONValue {
        .object([
            "endpoint_up": .bool(endpointUp),
            "socket": .string(socketPath),
            "harnesses": .array(harnesses.map { harness in
                .object([
                    "name": .string(harness.name),
                    "title": .string(harness.title),
                    "installed": .bool(harness.installed),
                    "configured": .bool(harness.configured),
                    "skill": .bool(harness.skillInstalled),
                ])
            }),
        ])
    }
}

/// Reads the endpoint socket, PATH and each harness's config files off the
/// main thread. Every result is derived from disk or the socket at call time.
public enum SetupStatusReader {
    public static let endpointFileName = "app.sock"

    public static func appSocketPath(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String {
        if let explicit = nonEmpty(environment["DAVINCI_APP_SOCKET"]) { return explicit }
        let daemon: String
        if let custom = nonEmpty(environment["DAVINCI_SOCKET"]) {
            daemon = custom
        } else {
            daemon = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/daVinci/run/davincid.sock").path
        }
        let directory = (daemon as NSString).deletingLastPathComponent
        return (directory as NSString).appendingPathComponent(endpointFileName)
    }

    public static func snapshot(
        commands: [String: String],
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> SetupStatus {
        let socketPath = appSocketPath(environment: environment)
        let endpointUp = canConnect(toSocketAt: socketPath)
        let pathEntries = (environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin")
            .split(separator: ":")
            .map(String.init)
        let harnesses = commands.keys.sorted().map { name in
            let program = programName(in: commands[name] ?? "")
            return HarnessStatus(
                name: name,
                installed: isInstalled(program: program, pathEntries: pathEntries),
                configured: hasMCPEntry(name: name, home: home),
                skillInstalled: hasSkill(name: name, home: home)
            )
        }
        return SetupStatus(endpointUp: endpointUp, socketPath: socketPath, harnesses: harnesses)
    }

    /// True when a Unix socket at `path` accepts a connection. A missing or
    /// stale file answers false, the same check the CLI uses to find the app.
    public static func canConnect(toSocketAt path: String) -> Bool {
        guard !path.isEmpty else { return false }
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard bytes.count < capacity, !bytes.contains(0) else { return false }
        withUnsafeMutablePointer(to: &address.sun_path) { pointer in
            pointer.withMemoryRebound(to: UInt8.self, capacity: capacity) { destination in
                for (index, byte) in bytes.enumerated() { destination[index] = byte }
                destination[bytes.count] = 0
            }
        }
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddress in
                connect(descriptor, socketAddress, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        return result == 0
    }

    static func programName(in command: String) -> String {
        let first = command.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
        return first.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
    }

    static func isInstalled(program: String, pathEntries: [String]) -> Bool {
        guard !program.isEmpty else { return false }
        if program.contains("/") {
            return FileManager.default.isExecutableFile(atPath: program)
        }
        for entry in pathEntries where !entry.isEmpty {
            let candidate = (entry as NSString).appendingPathComponent(program)
            if FileManager.default.isExecutableFile(atPath: candidate) { return true }
        }
        return false
    }

    public static func hasMCPEntry(name: String, home: URL) -> Bool {
        switch name {
        case "claude":
            guard let root = jsonObject(at: home.appendingPathComponent(".claude.json")),
                  let servers = root["mcpServers"] as? [String: Any]
            else { return false }
            return servers["davinci"] != nil
        case "codex":
            guard let text = fileText(at: home.appendingPathComponent(".codex/config.toml")) else { return false }
            return text.split(whereSeparator: \.isNewline).contains { line in
                let section = line.split(separator: "#", maxSplits: 1).first.map(String.init) ?? ""
                return section.trimmingCharacters(in: .whitespaces) == "[mcp_servers.davinci]"
            }
        case "opencode":
            guard let root = jsonObject(at: home.appendingPathComponent(".config/opencode/opencode.json")),
                  let servers = root["mcp"] as? [String: Any]
            else { return false }
            return servers["davinci"] != nil
        default:
            return false
        }
    }

    public static func hasSkill(name: String, home: URL) -> Bool {
        let relative: String?
        switch name {
        case "claude": relative = ".claude/skills/davinci/SKILL.md"
        case "codex": relative = ".codex/skills/davinci/SKILL.md"
        case "opencode": relative = ".config/opencode/skills/davinci/SKILL.md"
        default: relative = nil
        }
        guard let relative else { return false }
        return FileManager.default.fileExists(atPath: home.appendingPathComponent(relative).path)
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }

    private static func jsonObject(at url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func fileText(at url: URL) -> String? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
