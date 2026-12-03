import Darwin
import Foundation

/// Why a bundled launch agent cannot be registered. Values are static names so
/// a failure can be logged without recording a path, environment value or
/// terminal content.
public enum LaunchAgentError: Error, Equatable, Sendable {
    case invalidBundleIdentifier
    case missingManifest
    case unreadableManifest
    case malformedManifest
    case wrongManifestField(LaunchAgentField)
    case forbiddenEnvironment
    case missingProgram
    case serviceUnavailable
    case registrationFailed
    case unregistrationFailed
    case recordWriteFailed

    public var code: String {
        switch self {
        case .invalidBundleIdentifier: "invalid_bundle_identifier"
        case .missingManifest: "missing_manifest"
        case .unreadableManifest: "unreadable_manifest"
        case .malformedManifest: "malformed_manifest"
        case let .wrongManifestField(field): "wrong_\(field.rawValue)"
        case .forbiddenEnvironment: "forbidden_environment"
        case .missingProgram: "missing_program"
        case .serviceUnavailable: "service_unavailable"
        case .registrationFailed: "registration_failed"
        case .unregistrationFailed: "unregistration_failed"
        case .recordWriteFailed: "record_write_failed"
        }
    }
}

public enum LaunchAgentField: String, Equatable, Sendable {
    case label
    case program
    case associatedBundleIdentifiers
    case runAtLoad
    case processType
    case sessionType
    case keepAlive
    case throttleInterval
}

/// The fixed shape of the bundled agent plist. P0.7 found that `SMAppService`
/// treats the plist as packaging input: a malformed file fails registration,
/// so the app validates it before asking launchd to load anything.
public struct LaunchAgentManifest: Equatable, Sendable {
    public static let plistDirectory = "Contents/Library/LaunchAgents"
    public static let programPath = "Contents/MacOS/davincid"
    public static let processType = "Interactive"
    public static let sessionType = "Aqua"
    public static let throttleInterval = 10

    public let bundleIdentifier: String

    public init(bundleIdentifier: String) throws {
        guard Self.isValidBundleIdentifier(bundleIdentifier) else {
            throw LaunchAgentError.invalidBundleIdentifier
        }
        self.bundleIdentifier = bundleIdentifier
    }

    public var label: String { "\(bundleIdentifier).agent" }

    public var plistName: String { "\(label).plist" }

    /// A login shell must get its environment from P1.5, not from a plist.
    /// launchd's default PATH and its inherited `SSH_AUTH_SOCK` were both
    /// wrong in the P0.7 probe, so the agent accepts no environment at all.

    private static func isValidBundleIdentifier(_ value: String) -> Bool {
        guard !value.isEmpty, value.count <= 255 else { return false }
        guard value.first != ".", value.last != "." else { return false }
        return value.allSatisfy { character in
            character.isASCII
                && (character.isLetter || character.isNumber
                    || character == "." || character == "-")
        }
    }
}

/// Parsed and validated agent plist fields. The app only needs the values it
/// checks; launchd reads the file itself.
public struct LaunchAgentDefinition: Equatable, Sendable {
    public let label: String
    public let bundleIdentifier: String
    public let programPath: String
    public let processType: String
    public let sessionType: String
    public let runAtLoad: Bool
    public let restartOnFailure: Bool
    public let throttleInterval: Int

    public init(
        label: String,
        bundleIdentifier: String,
        programPath: String,
        processType: String,
        sessionType: String,
        runAtLoad: Bool,
        restartOnFailure: Bool,
        throttleInterval: Int
    ) {
        self.label = label
        self.bundleIdentifier = bundleIdentifier
        self.programPath = programPath
        self.processType = processType
        self.sessionType = sessionType
        self.runAtLoad = runAtLoad
        self.restartOnFailure = restartOnFailure
        self.throttleInterval = throttleInterval
    }

    public static func parse(
        _ data: Data,
        bundleIdentifier: String
    ) throws -> LaunchAgentDefinition {
        let manifest = try LaunchAgentManifest(bundleIdentifier: bundleIdentifier)
        let object: Any
        do {
            object = try PropertyListSerialization.propertyList(
                from: data,
                options: [],
                format: nil
            )
        } catch {
            throw LaunchAgentError.malformedManifest
        }
        guard let dictionary = object as? [String: Any] else {
            throw LaunchAgentError.malformedManifest
        }

        guard let label = dictionary["Label"] as? String, label == manifest.label else {
            throw LaunchAgentError.wrongManifestField(.label)
        }
        guard let program = dictionary["BundleProgram"] as? String,
              program == LaunchAgentManifest.programPath
        else {
            throw LaunchAgentError.wrongManifestField(.program)
        }
        guard let identifiers = dictionary["AssociatedBundleIdentifiers"] as? [String],
              identifiers.contains(bundleIdentifier)
        else {
            throw LaunchAgentError.wrongManifestField(.associatedBundleIdentifiers)
        }
        guard let runAtLoad = dictionary["RunAtLoad"] as? Bool, runAtLoad else {
            throw LaunchAgentError.wrongManifestField(.runAtLoad)
        }
        guard let processType = dictionary["ProcessType"] as? String,
              processType == LaunchAgentManifest.processType
        else {
            throw LaunchAgentError.wrongManifestField(.processType)
        }
        guard let sessionType = dictionary["LimitLoadToSessionType"] as? String,
              sessionType == LaunchAgentManifest.sessionType
        else {
            throw LaunchAgentError.wrongManifestField(.sessionType)
        }
        guard let keepAlive = dictionary["KeepAlive"] as? [String: Any],
              let successfulExit = keepAlive["SuccessfulExit"] as? Bool,
              successfulExit == false
        else {
            throw LaunchAgentError.wrongManifestField(.keepAlive)
        }
        guard let throttle = dictionary["ThrottleInterval"] as? Int,
              throttle >= LaunchAgentManifest.throttleInterval
        else {
            throw LaunchAgentError.wrongManifestField(.throttleInterval)
        }
        if dictionary["EnvironmentVariables"] != nil {
            throw LaunchAgentError.forbiddenEnvironment
        }

        return LaunchAgentDefinition(
            label: label,
            bundleIdentifier: bundleIdentifier,
            programPath: program,
            processType: processType,
            sessionType: sessionType,
            runAtLoad: runAtLoad,
            restartOnFailure: successfulExit == false,
            throttleInterval: throttle
        )
    }
}

/// File identity used to notice an in-place app update. The bundle path alone
/// misses a replaced `davincid`, whose signature launchd has pinned.
public struct LaunchAgentFingerprint: Codable, Equatable, Sendable {
    public let path: String
    public let device: UInt64
    public let inode: UInt64
    public let size: UInt64
    public let modifiedSeconds: Int64
    public let modifiedNanoseconds: Int64

    public init(
        path: String,
        device: UInt64,
        inode: UInt64,
        size: UInt64,
        modifiedSeconds: Int64,
        modifiedNanoseconds: Int64
    ) {
        self.path = path
        self.device = device
        self.inode = inode
        self.size = size
        self.modifiedSeconds = modifiedSeconds
        self.modifiedNanoseconds = modifiedNanoseconds
    }

    public static func read(at url: URL) throws -> LaunchAgentFingerprint {
        var info = stat()
        guard stat(url.path, &info) == 0 else {
            throw LaunchAgentError.missingProgram
        }
        guard (info.st_mode & S_IFMT) == S_IFREG else {
            throw LaunchAgentError.missingProgram
        }
        return LaunchAgentFingerprint(
            path: url.path,
            device: UInt64(info.st_dev),
            inode: UInt64(info.st_ino),
            size: UInt64(info.st_size),
            modifiedSeconds: Int64(info.st_mtimespec.tv_sec),
            modifiedNanoseconds: Int64(info.st_mtimespec.tv_nsec)
        )
    }
}
