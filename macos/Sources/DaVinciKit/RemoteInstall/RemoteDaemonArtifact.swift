import CryptoKit
import Foundation

/// One local daemon image that is ready to send. `load` refuses anything that
/// is not a regular file, is absurdly large, or lacks both macOS slices, so a
/// truncated or single-architecture build never reaches a remote account.
public struct RemoteDaemonArtifact: Equatable, Sendable {
    public static let maxBytes = 64 * 1024 * 1024

    public let data: Data
    public let sha256: String
    public let architectures: [String]

    public var isUniversal: Bool {
        Set(architectures).isSuperset(of: ["arm64", "x86_64"])
    }

    public static func load(from url: URL) throws -> RemoteDaemonArtifact {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
              !isDirectory.boolValue
        else {
            throw RemoteInstallError.artifactMissing
        }
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let sizeNumber = attributes[.size] as? NSNumber,
              sizeNumber.uint64Value > 0
        else {
            throw RemoteInstallError.artifactMissing
        }
        let size = sizeNumber.uint64Value
        guard size <= UInt64(maxBytes) else { throw RemoteInstallError.artifactTooLarge }

        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw RemoteInstallError.artifactUnreadable
        }
        guard data.count > 0, data.count <= maxBytes else {
            throw RemoteInstallError.artifactTooLarge
        }

        let architectures = try MachOArchitectureReader.read(data)
            .map(\.rawValue)
            .sorted()
        guard architectures.contains("arm64"), architectures.contains("x86_64") else {
            throw RemoteInstallError.notUniversal
        }

        let digest = SHA256.hash(data: data)
        let sha256 = digest.map { String(format: "%02x", $0) }.joined()
        return RemoteDaemonArtifact(
            data: data,
            sha256: sha256,
            architectures: architectures
        )
    }

    /// Loads and validates a single-architecture Linux ELF daemon image.
    public static func loadLinux(
        from url: URL,
        expectedArchitecture: String
    ) throws -> RemoteDaemonArtifact {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
              !isDirectory.boolValue
        else {
            throw RemoteInstallError.artifactMissing
        }
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let sizeNumber = attributes[.size] as? NSNumber,
              sizeNumber.uint64Value > 0
        else {
            throw RemoteInstallError.artifactMissing
        }
        let size = sizeNumber.uint64Value
        guard size <= UInt64(maxBytes) else { throw RemoteInstallError.artifactTooLarge }

        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw RemoteInstallError.artifactUnreadable
        }
        guard data.count > 0, data.count <= maxBytes else {
            throw RemoteInstallError.artifactTooLarge
        }

        let arch = try ELFArchitectureReader.read(data)
        guard arch.rawValue == expectedArchitecture else {
            throw RemoteInstallError.architectureMismatch
        }

        let digest = SHA256.hash(data: data)
        let sha256 = digest.map { String(format: "%02x", $0) }.joined()
        return RemoteDaemonArtifact(
            data: data,
            sha256: sha256,
            architectures: [arch.rawValue]
        )
    }
}

/// The signature check is separate from parsing so tests can exercise install
/// sequencing without a Developer ID identity. The app runs the default check
/// off the main thread; `codesign` only reads the image.
public protocol RemoteDaemonSignatureChecking: Sendable {
    func verifySignature(at url: URL) throws
}

public struct CodesignRemoteDaemonSignature: RemoteDaemonSignatureChecking {
    public let codesign: URL

    public init(codesign: URL = URL(fileURLWithPath: "/usr/bin/codesign")) {
        self.codesign = codesign
    }

    public func verifySignature(at url: URL) throws {
        let process = Process()
        process.executableURL = codesign
        process.arguments = ["--verify", "--strict", url.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw RemoteInstallError.signatureInvalid
        }
        process.waitUntilExit()
        guard process.terminationReason == .exit,
              process.terminationStatus == 0
        else {
            throw RemoteInstallError.signatureInvalid
        }
    }
}

enum MachOArchitecture: String, Sendable {
    case arm64
    case x86_64
}

/// Reads just enough Mach-O to name the CPU slices. Fat headers and fields are
/// bounds-checked before use; a malformed value is rejected rather than
/// accepted as an empty set.
enum MachOArchitectureReader {
    private static let fatMagic: UInt32 = 0xcafe_babe
    private static let fatMagic64: UInt32 = 0xcafe_babf
    private static let fatCigam: UInt32 = 0xbeba_feca
    private static let fatCigam64: UInt32 = 0xbfba_feca
    private static let thinMagic64: UInt32 = 0xfeed_facf
    private static let thinMagic32: UInt32 = 0xfeed_face
    private static let cpuArm64: Int32 = 0x0100_000c
    private static let cpuX86_64: Int32 = 0x0100_0007
    private static let maxArchitectures = 32

    static func read(_ data: Data) throws -> Set<MachOArchitecture> {
        guard data.count >= 8 else { throw RemoteInstallError.malformedMachO }
        return try data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            func big(_ offset: Int) -> UInt32 {
                (UInt32(bytes[offset]) << 24)
                    | (UInt32(bytes[offset + 1]) << 16)
                    | (UInt32(bytes[offset + 2]) << 8)
                    | UInt32(bytes[offset + 3])
            }
            func little(_ offset: Int) -> UInt32 {
                UInt32(bytes[offset])
                    | (UInt32(bytes[offset + 1]) << 8)
                    | (UInt32(bytes[offset + 2]) << 16)
                    | (UInt32(bytes[offset + 3]) << 24)
            }
            func decode(wide: Bool, bigEndian: Bool) throws -> Set<MachOArchitecture> {
                guard data.count >= 8 else { throw RemoteInstallError.malformedMachO }
                let word = bigEndian ? big : little
                let count = Int(word(4))
                guard count > 0, count <= maxArchitectures else {
                    throw RemoteInstallError.malformedMachO
                }
                let entrySize = wide ? 32 : 20
                guard count <= (data.count - 8) / entrySize else {
                    throw RemoteInstallError.malformedMachO
                }
                var result: Set<MachOArchitecture> = []
                for index in 0..<count {
                    let base = 8 + index * entrySize
                    let cpu = Int32(bitPattern: word(base))
                    let offset: UInt64
                    let size: UInt64
                    if wide {
                        func wideWord(_ at: Int) -> UInt64 {
                            let first = UInt64(word(at))
                            let second = UInt64(word(at + 4))
                            let low = bigEndian ? second : first
                            let high = bigEndian ? first : second
                            return (high << 32) | low
                        }
                        offset = wideWord(base + 8)
                        size = wideWord(base + 16)
                    } else {
                        offset = UInt64(word(base + 8))
                        size = UInt64(word(base + 12))
                    }
                    guard offset <= UInt64(data.count),
                          size <= UInt64(data.count) - offset
                    else {
                        throw RemoteInstallError.malformedMachO
                    }
                    if cpu == cpuArm64 {
                        result.insert(.arm64)
                    } else if cpu == cpuX86_64 {
                        result.insert(.x86_64)
                    }
                }
                return result
            }

            let magic = big(0)
            switch magic {
            case fatMagic:
                return try decode(wide: false, bigEndian: true)
            case fatCigam:
                return try decode(wide: false, bigEndian: false)
            case fatMagic64:
                return try decode(wide: true, bigEndian: true)
            case fatCigam64:
                return try decode(wide: true, bigEndian: false)
            case thinMagic64, thinMagic32:
                return try thin(cpu: Int32(bitPattern: big(4)))
            default:
                let littleMagic = little(0)
                switch littleMagic {
                case thinMagic64, thinMagic32:
                    return try thin(cpu: Int32(bitPattern: little(4)))
                default:
                    throw RemoteInstallError.malformedMachO
                }
            }
        }
    }

    private static func thin(cpu: Int32) throws -> Set<MachOArchitecture> {
        switch cpu {
        case cpuArm64: return [.arm64]
        case cpuX86_64: return [.x86_64]
        default: return []
        }
    }
}

/// Reads the ELF64 header to identify the target Linux CPU architecture.
/// Malformed or unsupported ELF headers are rejected rather than accepted.
enum ELFArchitectureReader {
    private static let elfHeaderSize = 64
    private static let elfClass64: UInt8 = 2
    private static let elfDataLSB: UInt8 = 1
    private static let typeExec: UInt16 = 2
    private static let typeDyn: UInt16 = 3
    private static let machineX86_64: UInt16 = 0x003e
    private static let machineAArch64: UInt16 = 0x00b7

    static func read(_ data: Data) throws -> MachOArchitecture {
        guard data.count >= elfHeaderSize else { throw RemoteInstallError.malformedELF }
        return try data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            guard bytes[0] == 0x7f,
                  bytes[1] == UInt8(ascii: "E"),
                  bytes[2] == UInt8(ascii: "L"),
                  bytes[3] == UInt8(ascii: "F")
            else {
                throw RemoteInstallError.malformedELF
            }
            guard bytes[4] == elfClass64, bytes[5] == elfDataLSB else {
                throw RemoteInstallError.malformedELF
            }
            let eType = UInt16(bytes[16]) | (UInt16(bytes[17]) << 8)
            guard eType == typeExec || eType == typeDyn else {
                throw RemoteInstallError.malformedELF
            }
            let eMachine = UInt16(bytes[18]) | (UInt16(bytes[19]) << 8)
            switch eMachine {
            case machineX86_64:
                return .x86_64
            case machineAArch64:
                return .arm64
            default:
                throw RemoteInstallError.malformedELF
            }
        }
    }
}
