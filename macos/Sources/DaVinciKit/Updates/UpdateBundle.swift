import Foundation
import Security

/// The parts of an app bundle that an update must agree with. Reading this
/// does not execute the bundle or touch any process.
public struct UpdateBundleIdentity: Equatable, Sendable {
    public let bundleIdentifier: String
    public let version: UpdateVersion
    public let build: Int
    public let executableName: String

    public init(
        bundleIdentifier: String,
        version: UpdateVersion,
        build: Int,
        executableName: String
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.version = version
        self.build = build
        self.executableName = executableName
    }

    public static let maxInfoBytes = 1024 * 1024

    public static func read(from bundleURL: URL) throws -> UpdateBundleIdentity {
        guard bundleURL.pathExtension == "app" else {
            throw UpdateBundleError.notAnAppBundle
        }
        let infoURL = bundleURL.appendingPathComponent("Contents/Info.plist")
        let data: Data
        do {
            let values = try infoURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard values.isRegularFile == true,
                  let size = values.fileSize,
                  size > 0,
                  size <= maxInfoBytes
            else {
                throw UpdateBundleError.invalidIdentity
            }
            data = try Data(contentsOf: infoURL)
        } catch let error as UpdateBundleError {
            throw error
        } catch {
            throw UpdateBundleError.missingInfo
        }

        guard let object = try? PropertyListSerialization.propertyList(
            from: data,
            options: [],
            format: nil
        ), let dictionary = object as? [String: Any]
        else {
            throw UpdateBundleError.invalidIdentity
        }

        guard let identifier = dictionary["CFBundleIdentifier"] as? String,
              isValidIdentifier(identifier)
        else {
            throw UpdateBundleError.invalidIdentity
        }
        guard let versionText = dictionary["CFBundleShortVersionString"] as? String,
              let version = UpdateVersion(versionText)
        else {
            throw UpdateBundleError.invalidIdentity
        }
        guard let build = buildNumber(dictionary["CFBundleVersion"]) else {
            throw UpdateBundleError.invalidIdentity
        }
        guard let executable = dictionary["CFBundleExecutable"] as? String,
              isValidExecutableName(executable)
        else {
            throw UpdateBundleError.invalidIdentity
        }
        if let packageType = dictionary["CFBundlePackageType"] as? String,
           packageType != "APPL"
        {
            throw UpdateBundleError.invalidIdentity
        }

        let executableURL = bundleURL.appendingPathComponent("Contents/MacOS/\(executable)")
        guard FileManager.default.fileExists(atPath: executableURL.path) else {
            throw UpdateBundleError.missingExecutable
        }

        return UpdateBundleIdentity(
            bundleIdentifier: identifier,
            version: version,
            build: build,
            executableName: executable
        )
    }

    private static func buildNumber(_ value: Any?) -> Int? {
        let text: String
        if let string = value as? String {
            text = string
        } else if let number = value as? NSNumber {
            text = number.stringValue
        } else {
            return nil
        }
        guard !text.isEmpty,
              text.utf8.count <= 9,
              text.allSatisfy(\.isNumber),
              let build = Int(text),
              (1...2_000_000_000).contains(build)
        else {
            return nil
        }
        return build
    }

    private static func isValidIdentifier(_ text: String) -> Bool {
        guard !text.isEmpty, text.utf8.count <= 255 else { return false }
        let allowed = text.unicodeScalars.allSatisfy {
            ($0.value >= 0x41 && $0.value <= 0x5A)
                || ($0.value >= 0x61 && $0.value <= 0x7A)
                || ($0.value >= 0x30 && $0.value <= 0x39)
                || $0 == "." || $0 == "-"
        }
        return allowed && !text.hasPrefix(".") && !text.hasSuffix(".") && !text.contains("..")
    }

    private static func isValidExecutableName(_ text: String) -> Bool {
        !text.isEmpty
            && text.utf8.count <= 255
            && !text.contains("/")
            && text != "."
            && text != ".."
    }
}

public enum UpdateBundleError: Error, Equatable, CustomStringConvertible {
    case notAnAppBundle
    case missingInfo
    case invalidIdentity
    case missingExecutable
    case symlinkEscapesBundle
    case signatureMissing
    case signatureInvalid
    case signatureIdentifierMismatch
    case signatureTeamMismatch

    public var description: String {
        switch self {
        case .notAnAppBundle: "the downloaded item is not an app bundle"
        case .missingInfo: "the downloaded app has no readable Info.plist"
        case .invalidIdentity: "the downloaded app has an invalid identity"
        case .missingExecutable: "the downloaded app has no executable"
        case .symlinkEscapesBundle: "the downloaded app contains a symlink outside itself"
        case .signatureMissing: "the downloaded app is not signed"
        case .signatureInvalid: "the downloaded app's signature is not valid"
        case .signatureIdentifierMismatch: "the downloaded app's identifier does not match"
        case .signatureTeamMismatch: "the downloaded app's signing team does not match"
        }
    }
}

public protocol UpdateCodeSignatureChecking: Sendable {
    func teamIdentifier(of bundleAt: URL) throws -> String?
    func verify(
        bundleAt: URL,
        expectedIdentifier: String,
        expectedTeamIdentifier: String
    ) throws
}

/// Checks the copy on disk with the Security framework. Updates only replace
/// the app bundle; no code here starts, stops or signals another process.
public struct SystemCodeSignatureChecker: UpdateCodeSignatureChecking {
    public init() {}

    public func teamIdentifier(of bundleAt: URL) throws -> String? {
        let code = try staticCode(at: bundleAt)
        return try signingInformation(for: code)[kSecCodeInfoTeamIdentifier as String] as? String
    }

    public func verify(
        bundleAt: URL,
        expectedIdentifier: String,
        expectedTeamIdentifier: String
    ) throws {
        let code = try staticCode(at: bundleAt)
        let flags = SecCSFlags(
            rawValue: kSecCSCheckAllArchitectures
                | kSecCSCheckNestedCode
                | kSecCSStrictValidate
        )
        guard SecStaticCodeCheckValidity(code, flags, nil) == errSecSuccess else {
            throw UpdateBundleError.signatureInvalid
        }

        let information = try signingInformation(for: code)
        guard let identifier = information[kSecCodeInfoIdentifier as String] as? String else {
            throw UpdateBundleError.signatureMissing
        }
        guard identifier == expectedIdentifier else {
            throw UpdateBundleError.signatureIdentifierMismatch
        }
        guard let team = information[kSecCodeInfoTeamIdentifier as String] as? String,
              !team.isEmpty
        else {
            throw UpdateBundleError.signatureMissing
        }
        guard team == expectedTeamIdentifier else {
            throw UpdateBundleError.signatureTeamMismatch
        }
    }

    private func staticCode(at bundleURL: URL) throws -> SecStaticCode {
        var code: SecStaticCode?
        let status = SecStaticCodeCreateWithPath(bundleURL as CFURL, [], &code)
        guard status == errSecSuccess, let code else {
            throw UpdateBundleError.signatureMissing
        }
        return code
    }

    private func signingInformation(for code: SecStaticCode) throws -> [String: Any] {
        var information: CFDictionary?
        let status = SecCodeCopySigningInformation(
            code,
            SecCSFlags(rawValue: kSecCSSigningInformation),
            &information
        )
        guard status == errSecSuccess,
              let dictionary = information as? [String: Any]
        else {
            throw UpdateBundleError.signatureMissing
        }
        return dictionary
    }
}
