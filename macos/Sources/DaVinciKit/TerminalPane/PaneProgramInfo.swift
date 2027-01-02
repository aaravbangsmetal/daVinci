import CoreFoundation
import Foundation
import Workspace

/// What `pane.info` reported about a pane's foreground program. Every value
/// is untrusted program- or OS-controlled text: it is shown, never executed
/// and never logged.
public struct PaneProgramInfo: Equatable, Sendable {
    public var name: String?
    public var executable: String?
    public var cwd: String?
    public var title: String?
    /// The program's own progress report, from OSC 9;4.
    public var progress: WorkspacePaneProgress?
    var bellCount: UInt64?
    var exit: ExitStatus?

    struct ExitStatus: Equatable, Sendable {
        enum Kind: String, Sendable {
            case exit
            case signal
        }

        let kind: Kind
        let code: Int32

        var failed: Bool { kind == .signal || code != 0 }
    }

    /// True when the daemon actually described a foreground program. A title
    /// alone is not a program: an old daemon can keep one after its process
    /// left. An empty answer (a leader that is exiting, or set-user-ID facts
    /// on an old daemon) must not erase what this pane already showed.
    public var hasProgramFacts: Bool {
        name != nil || executable != nil
    }

    /// Keep the last known facts when a later answer describes no program.
    /// A real foreground answer replaces them wholesale, so a program's own
    /// title and progress disappear when its shell returns.
    public func merged(with answer: PaneProgramInfo) -> PaneProgramInfo {
        var result = answer.hasProgramFacts ? answer : self
        result.bellCount = answer.bellCount
        result.exit = answer.exit
        if answer.exit != nil { result.progress = nil }
        return result
    }

    public init(
        name: String? = nil,
        executable: String? = nil,
        cwd: String? = nil,
        title: String? = nil,
        progress: WorkspacePaneProgress? = nil
    ) {
        self.name = Self.clean(name)
        self.executable = Self.clean(executable, limit: 4096)
        self.cwd = Self.clean(cwd, limit: 4096)
        self.title = Self.cleanTitle(title)
        self.progress = progress
    }

    public init(result: [String: Any]) {
        self.init(
            name: result["name"] as? String,
            executable: result["executable"] as? String,
            cwd: result["cwd"] as? String,
            title: result["title"] as? String,
            progress: Self.progress(from: result["progress"])
        )
        bellCount = Self.integer(result["bell_count"])
        if let object = result["exit"] as? [String: Any],
           let raw = object["kind"] as? String, let kind = ExitStatus.Kind(rawValue: raw),
           let code: Int32 = Self.integer(object["code"]),
           (kind == .exit && (0...255).contains(code)) || (kind == .signal && code > 0)
        {
            exit = ExitStatus(kind: kind, code: code)
            progress = nil
        }
    }

    private static func integer<T: FixedWidthInteger>(_ value: Any?) -> T? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID()
        else { return nil }
        return T(number.stringValue)
    }

    /// Unknown states, malformed percents and anything that is not an object
    /// count as absent, as the `pane.info` contract says.
    static func progress(from value: Any?) -> WorkspacePaneProgress? {
        guard let object = value as? [String: Any],
              let raw = object["state"] as? String,
              let state = WorkspacePaneProgress.State(rawValue: raw)
        else { return nil }
        var percent: Int?
        if let number = object["percent"] as? NSNumber {
            let value = number.doubleValue
            if value.isFinite {
                percent = min(100, max(0, Int(value.rounded())))
            }
        }
        return WorkspacePaneProgress(state: state, percent: percent)
    }

    /// Control characters and surrounding space are dropped, and the length
    /// is bounded so a hostile title cannot stretch the title line. Paths get
    /// the protocol's path bound instead.
    static func clean(_ value: String?, limit: Int = 128) -> String? {
        guard let value else { return nil }
        let scalars = value.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
        let text = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        return text.count > limit ? String(text.prefix(limit)) : text
    }

    /// A program-set title is one line of chrome text: C0/C1 controls and the
    /// bidi overrides that could reorder the rest of the header are dropped,
    /// whitespace runs collapse, and the result is bounded by the token.
    static func cleanTitle(_ value: String?) -> String? {
        guard let value else { return nil }
        var scalars = String.UnicodeScalarView()
        var pendingSpace = false
        for scalar in value.unicodeScalars {
            // Whitespace collapses first, so a newline or tab becomes the one
            // space between words instead of being dropped as a control.
            if CharacterSet.whitespacesAndNewlines.contains(scalar) {
                pendingSpace = !scalars.isEmpty
                continue
            }
            if CharacterSet.controlCharacters.contains(scalar)
                || (0x202A...0x202E).contains(scalar.value)
                || (0x2066...0x2069).contains(scalar.value)
            {
                continue
            }
            if pendingSpace {
                scalars.append(" ")
                pendingSpace = false
            }
            scalars.append(scalar)
        }
        let text = String(scalars).trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        let limit = DesignTokens.Limit.paneTitle
        return text.count > limit ? String(text.prefix(limit)) : text
    }
}

/// A pane header's title line and its path subtitle.
///
/// A user rename wins, then the title the foreground program set, then the
/// program's display name plus its working directory. Before the first answer
/// the title is empty: the program owns the header, so daVinci never invents
/// a name or a starting placeholder.
public struct PaneTitle: Equatable, Sendable {
    public let title: String
    /// The working directory, home-shortened, when it is not the title. A
    /// program-set title owns the whole line, so it has no subtitle.
    public let directory: String?
    /// The working directory as reported, for the path label's tooltip.
    public let fullPath: String?

    public init(
        explicitName: String?,
        programTitle: String? = nil,
        programName: String?,
        cwd: String?,
        home: String = NSHomeDirectory()
    ) {
        let renamed = TabTitle.clean(explicitName)
        let title = PaneProgramInfo.cleanTitle(programTitle)
        let program = PaneProgramInfo.clean(programName)
        let path = PaneProgramInfo.clean(cwd, limit: 4096)
        let directoryName = path.map(TabTitle.directoryName)
        let shortened = path.map { PaneTitle.shortened($0, home: home) }
        let resolved: String
        if let renamed {
            resolved = renamed
            self.directory = shortened == renamed ? nil : shortened
        } else if let title {
            resolved = title
            self.directory = nil
        } else if let program {
            resolved = program
            self.directory = shortened == program ? nil : shortened
        } else if let directoryName {
            resolved = directoryName
            self.directory = shortened == directoryName ? nil : shortened
        } else {
            resolved = ""
            self.directory = nil
        }
        self.title = resolved
        self.fullPath = path
    }

    static func shortened(_ path: String, home: String) -> String {
        guard !home.isEmpty, home != "/" else { return path }
        if path == home { return "~" }
        if path.hasPrefix(home + "/") {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }
}

/// Turns a program's process facts into the name a person knows it by,
/// without a per-program table: an app bundle's display name, then a package
/// manifest's display name, then the process name as the OS reports it, so a
/// shell reads `zsh`. A program-set title is used only when the process name
/// is unusable, such as a bare version number.
public final class PaneProgramNamer: @unchecked Sendable {
    private let fileManager: FileManager
    private let lock = NSLock()
    private var cache: [String: String?] = [:]
    private let cacheLimit = 128

    public init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
    }

    /// `readsFiles` is false for a remote machine, whose paths mean nothing
    /// on this Mac.
    public func displayName(for info: PaneProgramInfo, readsFiles: Bool) -> String? {
        if readsFiles, let executable = info.executable, executable.hasPrefix("/"),
           let derived = metadataName(forExecutable: executable) {
            return derived
        }
        if let name = info.name, name.contains(where: \.isLetter) {
            return name
        }
        // A title outlives the process that set it. Without a name or an
        // executable the daemon has no live program to describe, so the last
        // title is not a program name.
        if info.name != nil || info.executable != nil, let title = info.title {
            return title
        }
        if let executable = info.executable {
            return Self.meaningfulComponent(of: executable)
        }
        return info.name
    }

    private func metadataName(forExecutable path: String) -> String? {
        lock.lock()
        if let cached = cache[path] {
            lock.unlock()
            return cached
        }
        lock.unlock()
        let found = searchMetadata(from: URL(fileURLWithPath: path))
        lock.lock()
        if cache.count >= cacheLimit { cache.removeAll(keepingCapacity: true) }
        cache[path] = found
        lock.unlock()
        return found
    }

    /// Walks up a few directories from the executable. The walk stops at the
    /// home directory or the volume root, so an unrelated manifest higher up
    /// is never mistaken for the program's own.
    private func searchMetadata(from executable: URL) -> String? {
        let home = fileManager.homeDirectoryForCurrentUser.standardizedFileURL.path
        var directory = executable.deletingLastPathComponent()
        for _ in 0..<6 {
            let path = directory.standardizedFileURL.path
            if path == "/" || path == home { return nil }
            if directory.pathExtension == "app",
               let bundle = Bundle(url: directory),
               let name = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String),
               let cleaned = PaneProgramInfo.clean(name) {
                return cleaned
            }
            let manifest = directory.appendingPathComponent("package.json")
            if let name = packageName(at: manifest) {
                return name
            }
            directory = directory.deletingLastPathComponent()
        }
        return nil
    }

    private func packageName(at url: URL) -> String? {
        guard let attributes = try? fileManager.attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? NSNumber, size.intValue <= 256 * 1024,
              let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        if let display = PaneProgramInfo.clean(object["displayName"] as? String) {
            return display
        }
        guard let raw = PaneProgramInfo.clean(object["name"] as? String) else { return nil }
        return Self.title(fromPackageName: raw)
    }

    /// `@scope/claude-code` reads as "Claude Code".
    static func title(fromPackageName raw: String) -> String {
        let base = raw.split(separator: "/").last.map(String.init) ?? raw
        return base
            .split(whereSeparator: { $0 == "-" || $0 == "_" || $0 == "." })
            .map { word in word.prefix(1).uppercased() + word.dropFirst() }
            .joined(separator: " ")
    }

    /// For an executable named like a version, the nearest directory whose
    /// name contains a letter and is not a layout folder names the program.
    static func meaningfulComponent(of path: String) -> String? {
        let layout: Set<String> = ["bin", "versions", "releases", "libexec", "current", "lib"]
        for component in path.split(separator: "/").reversed().map(String.init)
        where component.contains(where: \.isLetter) && !layout.contains(component.lowercased()) {
            return component
        }
        return nil
    }
}
