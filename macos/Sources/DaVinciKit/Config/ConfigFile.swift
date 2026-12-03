import Darwin
import Foundation

/// Reads and creates the commented preference file. The file is app state,
/// not the daemon's layout contract, so it lives beside the other app files
/// and never contains terminal contents.
public enum ConfigFile {
    public static let fileName = "config.toml"

    public static func defaultURL(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        if let custom = environment["DAVINCI_STATE_DIR"], !custom.isEmpty {
            return URL(fileURLWithPath: custom, isDirectory: true)
                .appendingPathComponent(fileName)
        }
        let support =
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory())
                .appendingPathComponent("Library/Application Support", isDirectory: true)
        return support
            .appendingPathComponent("daVinci", isDirectory: true)
            .appendingPathComponent(fileName)
    }

    /// `nil` data means the file is absent, which is not an error: it is the
    /// perfect default. `createIfMissing` is only true at launch, so a user
    /// who deletes the file keeps defaults instead of fighting a recreate.
    public static func read(
        at url: URL,
        createIfMissing: Bool
    ) -> Result<Data?, ConfigError> {
        guard FileManager.default.fileExists(atPath: url.path) else {
            guard createIfMissing else { return .success(nil) }
            do {
                try writeDefault(to: url)
                return .success(nil)
            } catch {
                return .failure(
                    ConfigError(line: 1, reason: "could not create the default file")
                )
            }
        }

        do {
            return .success(try readFile(at: url))
        } catch let error as ConfigError {
            return .failure(error)
        } catch {
            return .failure(ConfigError(line: 1, reason: "could not read the file"))
        }
    }

    public static func load(
        at url: URL,
        createIfMissing: Bool
    ) -> Result<AppConfig, ConfigError> {
        read(at: url, createIfMissing: createIfMissing).flatMap { data in
            do {
                return .success(try ConfigLoader.parse(data ?? Data()))
            } catch let error as ConfigError {
                return .failure(error)
            } catch {
                return .failure(ConfigError(line: 1, reason: "could not parse the file"))
            }
        }
    }

    public static func writeDefault(to url: URL) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try Data(ConfigLoader.defaultFile.utf8).write(to: url, options: [.atomic])
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: url.path
        )
    }

    private static func readFile(at url: URL) throws -> Data {
        let descriptor = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else {
            throw ConfigError(line: 1, reason: "could not open the file")
        }
        defer { close(descriptor) }

        var info = stat()
        guard fstat(descriptor, &info) == 0 else {
            throw ConfigError(line: 1, reason: "could not inspect the file")
        }
        guard (info.st_mode & S_IFMT) == S_IFREG else {
            throw ConfigError(line: 1, reason: "not a regular file")
        }

        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        let limit = ConfigLoader.maxBytes + 1
        while data.count < limit {
            let want = min(buffer.count, limit - data.count)
            let count = buffer.withUnsafeMutableBytes { bytes in
                Darwin.read(descriptor, bytes.baseAddress, want)
            }
            if count < 0 {
                if errno == EINTR { continue }
                throw ConfigError(line: 1, reason: "could not read the file")
            }
            if count == 0 { break }
            data.append(contentsOf: buffer[0..<count])
        }
        guard data.count <= ConfigLoader.maxBytes else {
            throw ConfigError(
                line: 1,
                reason: "file is larger than \(ConfigLoader.maxBytes) bytes"
            )
        }
        return data
    }
}
