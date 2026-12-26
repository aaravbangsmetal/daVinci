import Foundation
import Darwin

/// A provider CLI found on the person's own system. daVinci never stores
/// credentials or provider configuration; the CLI supplies its signed-in state.
public enum CloudProvider: String, Equatable, Sendable, CaseIterable {
    case aws
    case gcp
    case azure

    public var executableName: String {
        switch self {
        case .aws: "aws"
        case .gcp: "gcloud"
        case .azure: "az"
        }
    }

    public var displayName: String {
        switch self {
        case .aws: "AWS"
        case .gcp: "Google Cloud"
        case .azure: "Azure"
        }
    }
}

public struct CloudInstance: Equatable, Sendable {
    public let provider: CloudProvider
    public let id: String
    public let name: String
    public let address: String?
    public let zone: String?
    public let status: String?

    public init(
        provider: CloudProvider,
        id: String,
        name: String,
        address: String? = nil,
        zone: String? = nil,
        status: String? = nil
    ) {
        self.provider = provider
        self.id = id
        self.name = name
        self.address = address
        self.zone = zone
        self.status = status
    }

    public var hostValue: String? {
        guard let address, !address.isEmpty else { return nil }
        return MachineHost(rawValue: address)?.rawValue
    }
}

public struct CloudProviderCLI: Equatable, Sendable {
    public let provider: CloudProvider
    public let executableURL: URL

    public init(provider: CloudProvider, executableURL: URL) {
        self.provider = provider
        self.executableURL = executableURL
    }
}

public enum CloudMachineCatalog {
    static let commandTimeout: TimeInterval = 5
    static let defaultMaximumOutputBytes = 32 * 1024 * 1024

    public static func discover(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> [CloudProviderCLI] {
        var directories = (environment["PATH"] ?? "")
            .split(separator: ":", omittingEmptySubsequences: true)
            .map { String($0) }
        for path in ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"] {
            if !directories.contains(path) { directories.append(path) }
        }
        return CloudProvider.allCases.compactMap { provider in
            for directory in directories {
                let url = URL(fileURLWithPath: directory)
                    .appendingPathComponent(provider.executableName)
                if FileManager.default.isExecutableFile(atPath: url.path) {
                    return CloudProviderCLI(provider: provider, executableURL: url)
                }
            }
            return nil
        }
    }

    public static func list(
        providers: [CloudProviderCLI]? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> [CloudInstance] {
        let installed = providers ?? discover(environment: environment)
        var result: [CloudInstance] = []
        for provider in installed {
            guard let output = run(provider: provider, environment: environment) else { continue }
            result.append(contentsOf: parse(output, provider: provider.provider))
        }
        return result.sorted {
            if $0.provider.rawValue != $1.provider.rawValue {
                return $0.provider.rawValue < $1.provider.rawValue
            }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    public static func parse(_ data: Data, provider: CloudProvider) -> [CloudInstance] {
        guard let value = try? JSONSerialization.jsonObject(with: data),
              let root = value as? [String: Any]
        else {
            guard let array = try? JSONSerialization.jsonObject(with: data) as? [Any] else {
                return []
            }
            return parseArray(array, provider: provider)
        }
        switch provider {
        case .aws:
            var array: [Any] = []
            if let reservations = root["Reservations"] as? [Any] {
                for reservation in reservations {
                    if let instances = (reservation as? [String: Any])?["Instances"] as? [Any] {
                        array.append(contentsOf: instances)
                    }
                }
            } else if let reservations = root["reservations"] as? [Any] {
                for reservation in reservations {
                    if let instances = (reservation as? [String: Any])?["instances"] as? [Any] {
                        array.append(contentsOf: instances)
                    }
                }
            }
            return parseArray(array, provider: provider)
        case .gcp:
            return parseArray([root], provider: provider)
        case .azure:
            return parseArray([root], provider: provider)
        }
    }

    public static func parse(_ text: String, provider: CloudProvider) -> [CloudInstance] {
        parse(Data(text.utf8), provider: provider)
    }

    private static func parseArray(_ array: [Any], provider: CloudProvider) -> [CloudInstance] {
        array.compactMap { item in
            guard let object = item as? [String: Any] else { return nil }
            switch provider {
            case .aws:
                let state = (object["State"] as? [String: Any])?["Name"] as? String
                let id = string(object["InstanceId"]) ?? string(object["instanceId"])
                let tags = object["Tags"] as? [Any]
                let name = tags?.compactMap { ($0 as? [String: Any]) }
                    .first(where: { ($0["Key"] as? String) == "Name" })?["Value"] as? String
                    ?? id
                guard let id else { return nil }
                let address = string(object["PublicIpAddress"])
                    ?? string(object["PublicDnsName"])
                return CloudInstance(provider: .aws, id: id, name: name ?? id,
                                     address: address,
                                     zone: (object["Placement"] as? [String: Any])?["AvailabilityZone"] as? String,
                                     status: state)
            case .gcp:
                let id = string(object["id"])
                    ?? string(object["name"])
                let name = string(object["name"])
                guard let id, let name else { return nil }
                let status = string(object["status"])
                let zone = (object["zone"] as? String)?.split(separator: "/").last.map(String.init)
                let address = gcpAddress(object)
                return CloudInstance(provider: .gcp, id: id, name: name,
                                     address: address, zone: zone, status: status)
            case .azure:
                let id = string(object["id"])
                    ?? string(object["vmId"])
                let name = string(object["name"])
                guard let id, let name else { return nil }
                let status = string(object["powerState"])
                    ?? string(object["provisioningState"])
                let address = string(object["publicIpAddress"])
                    ?? string(object["publicIps"])
                let zone = string(object["zone"])
                    ?? string(object["location"])
                return CloudInstance(provider: .azure, id: id, name: name,
                                     address: address, zone: zone, status: status)
            }
        }
    }

    private static func gcpAddress(_ object: [String: Any]) -> String? {
        guard let interfaces = object["networkInterfaces"] as? [Any] else { return nil }
        for interface in interfaces {
            guard let row = interface as? [String: Any] else { continue }
            if let configs = row["accessConfigs"] as? [Any] {
                for config in configs {
                    if let data = config as? [String: Any] {
                        if let address = string(data["natIP"]) ?? string(data["externalIp"]) {
                            return address
                        }
                    }
                }
            }
            if let address = string(row["accessConfigs"])
                ?? string(row["externalIp"])
            { return address }
        }
        return nil
    }

    private static func string(_ value: Any?) -> String? {
        guard let text = value as? String else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func run(
        provider: CloudProviderCLI,
        environment: [String: String]
    ) -> Data? {
        var commandEnvironment = environment
        commandEnvironment["AWS_PAGER"] = ""
        commandEnvironment["CLOUDSDK_CORE_DISABLE_PROMPTS"] = "1"
        return runCommand(
            executableURL: provider.executableURL,
            arguments: arguments(for: provider.provider),
            environment: commandEnvironment
        )
    }

    static func runCommand(
        executableURL: URL,
        arguments: [String],
        environment: [String: String],
        timeout: TimeInterval = commandTimeout,
        maximumOutputBytes: Int = defaultMaximumOutputBytes
    ) -> Data? {
        let process = Process()
        process.executableURL = executableURL
        process.arguments = arguments
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return nil
        }

        let capture = CloudProcessOutput(limit: maximumOutputBytes)
        let reader = DispatchGroup()
        reader.enter()
        DispatchQueue.global(qos: .utility).async {
            defer { reader.leave() }
            do {
                while true {
                    let chunk = try out.fileHandleForReading.read(upToCount: 64 * 1024) ?? Data()
                    if chunk.isEmpty { break }
                    capture.append(chunk)
                }
            } catch {
                capture.markReadFailed()
            }
        }

        let deadline = ProcessInfo.processInfo.systemUptime + max(0, timeout)
        var timedOut = false
        while process.isRunning {
            if ProcessInfo.processInfo.systemUptime >= deadline {
                timedOut = true
                process.terminate()
                break
            }
            Thread.sleep(forTimeInterval: 0.01)
        }
        if timedOut {
            let terminationDeadline = ProcessInfo.processInfo.systemUptime + 0.25
            while process.isRunning && ProcessInfo.processInfo.systemUptime < terminationDeadline {
                Thread.sleep(forTimeInterval: 0.01)
            }
            if process.isRunning {
                _ = kill(process.processIdentifier, SIGKILL)
            }
        }
        process.waitUntilExit()
        guard reader.wait(timeout: .now() + 1) == .success else {
            out.fileHandleForReading.closeFile()
            return nil
        }
        guard !timedOut, process.terminationStatus == 0 else { return nil }
        return capture.data
    }

    private static func arguments(for provider: CloudProvider) -> [String] {
        switch provider {
        case .aws:
            ["ec2", "describe-instances", "--output", "json", "--no-cli-pager"]
        case .gcp:
            ["--quiet", "compute", "instances", "list", "--format=json"]
        case .azure:
            ["vm", "list", "--output", "json", "--show-details"]
        }
    }
}

private final class CloudProcessOutput: @unchecked Sendable {
    private let lock = NSLock()
    private let limit: Int
    private var storage = Data()
    private var exceededLimit = false
    private var readFailed = false

    init(limit: Int) {
        self.limit = limit
    }

    func append(_ chunk: Data) {
        lock.lock()
        defer { lock.unlock() }
        guard !exceededLimit else { return }
        guard storage.count + chunk.count <= limit else {
            exceededLimit = true
            return
        }
        storage.append(chunk)
    }

    func markReadFailed() {
        lock.lock()
        readFailed = true
        lock.unlock()
    }

    var data: Data? {
        lock.lock()
        defer { lock.unlock() }
        guard !exceededLimit, !readFailed else { return nil }
        return storage
    }
}
