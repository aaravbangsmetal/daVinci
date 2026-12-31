import AppKit
import Foundation

/// Test hooks for `files.*` endpoint handlers when running headless checks.
@MainActor
public enum AgentFilesTestHooks {
    public static var openHandler: (@MainActor (URL, Bool) -> Bool)?
    public static var paneMachineResolver: (@MainActor (String) -> String?)?
}

@MainActor
enum AgentFilesHandlers {
    static func register(into router: AgentRouter) {
        router.register(FilesListHandler())
        router.register(FilesOpenHandler())
        router.register(FilesPreviewHandler())
        router.register(FilesCopyHandler())
    }
}

// MARK: - files.list

@MainActor
private struct FilesListHandler: AgentHandler {
    let method = "files.list"
    let effect: AgentEffect = .read

    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
        let object = try AgentExtrasValidation.object(params)
        let targetPane = try AgentPaneActValidation.optionalString(object, "pane") ?? context.pane
        let rawPath = try AgentPaneActValidation.optionalString(object, "path")
        let showHidden = try AgentPaneActValidation.optionalBool(object, "show_hidden") ?? false
        let descending = try AgentPaneActValidation.optionalBool(object, "descending") ?? false
        let filter = try AgentPaneActValidation.optionalString(object, "filter") ?? ""
        let sort = try AgentPaneActValidation.optionalString(object, "sort") ?? "name"
        guard ["name", "size", "modified", "kind"].contains(sort) else {
            throw AgentError(code: "invalid_params", message: "sort must be name, size, modified or kind")
        }
        let requestedLimit = try AgentPaneActValidation.optionalLimit(object) ?? 200
        let limit = min(max(requestedLimit, 1), 1000)

        let machine = AgentFilesSupport.paneMachine(paneID: targetPane)
        guard machine == "local" else {
            throw AgentError(code: "unsupported", message: "remote files listing requires an attached remote transport")
        }

        let directoryURL = AgentFilesSupport.resolveURL(rawPath: rawPath, paneID: targetPane)
            ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)

        let listing = try await Task.detached(priority: .userInitiated) {
            try AgentFilesSupport.listDirectory(
                at: directoryURL,
                showHidden: showHidden,
                filter: filter,
                sort: sort,
                descending: descending,
                limit: limit
            )
        }.value

        let entriesJSON: [JSONValue] = listing.entries.map { entry in
            .object([
                "name": .string(entry.name),
                "kind": .string(entry.kind),
                "size": .number(Double(entry.size)),
                "modified": .number(entry.modifiedTimestamp),
                "hidden": .bool(entry.isHidden),
            ])
        }

        return .object([
            "path": .string(directoryURL.path),
            "machine": .string(machine),
            "entries": .array(entriesJSON),
            "total": .number(Double(listing.total)),
            "truncated": .bool(listing.truncated),
        ])
    }
}

// MARK: - files.open

@MainActor
private struct FilesOpenHandler: AgentHandler {
    let method = "files.open"
    let effect: AgentEffect = .change

    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
        let object = try AgentExtrasValidation.object(params)
        let targetPane = try AgentPaneActValidation.optionalString(object, "pane") ?? context.pane
        guard let rawPath = try AgentPaneActValidation.optionalString(object, "path"), !rawPath.isEmpty else {
            throw AgentError(code: "invalid_params", message: "files.open needs a non-empty path")
        }
        let reveal = try AgentPaneActValidation.optionalBool(object, "reveal") ?? false

        let machine = AgentFilesSupport.paneMachine(paneID: targetPane)
        guard machine == "local" else {
            throw AgentError(code: "unsupported", message: "remote files open requires an attached remote transport")
        }

        guard let targetURL = AgentFilesSupport.resolveURL(rawPath: rawPath, paneID: targetPane) else {
            throw AgentError(code: "invalid_params", message: "invalid path")
        }

        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: targetURL.path, isDirectory: &isDir) else {
            throw AgentError(code: "not_found", message: "no such file or directory")
        }

        let opened: Bool
        if let hook = AgentFilesTestHooks.openHandler {
            opened = hook(targetURL, reveal)
        } else if reveal {
            NSWorkspace.shared.activateFileViewerSelecting([targetURL])
            opened = true
        } else {
            opened = NSWorkspace.shared.open(targetURL)
        }

        guard opened else {
            throw AgentError(code: "internal", message: "could not open path")
        }

        return .object([
            "path": .string(targetURL.path),
            "machine": .string(machine),
            "opened": .bool(true),
            "reveal": .bool(reveal),
            "is_directory": .bool(isDir.boolValue),
        ])
    }
}

// MARK: - files.preview

@MainActor
private struct FilesPreviewHandler: AgentHandler {
    let method = "files.preview"
    let effect: AgentEffect = .readContent

    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
        let object = try AgentExtrasValidation.object(params)
        let targetPane = try AgentPaneActValidation.optionalString(object, "pane") ?? context.pane
        guard let rawPath = try AgentPaneActValidation.optionalString(object, "path"), !rawPath.isEmpty else {
            throw AgentError(code: "invalid_params", message: "files.preview needs a non-empty path")
        }
        let requestedMax = try AgentPaneActValidation.optionalLimit(object, name: "max_bytes") ?? 16_384
        let maxBytes = min(max(requestedMax, 1), 65_536)

        if let targetPane, !targetPane.isEmpty {
            if let refusal = await AgentConsentGate.shared.requireContentGrant(pane: targetPane, context: context) {
                throw refusal
            }
        }

        let machine = AgentFilesSupport.paneMachine(paneID: targetPane)
        guard machine == "local" else {
            throw AgentError(code: "unsupported", message: "remote files preview requires an attached remote transport")
        }

        guard let targetURL = AgentFilesSupport.resolveURL(rawPath: rawPath, paneID: targetPane) else {
            throw AgentError(code: "invalid_params", message: "invalid path")
        }

        let preview = try await Task.detached(priority: .userInitiated) {
            try AgentFilesSupport.previewFile(at: targetURL, maxBytes: maxBytes)
        }.value

        return .object([
            "path": .string(targetURL.path),
            "machine": .string(machine),
            "kind": .string(preview.kind),
            "size": .number(Double(preview.size)),
            "encoding": preview.encoding.map { .string($0) } ?? .null,
            "preview": preview.text.map { .string($0) } ?? .null,
            "truncated": .bool(preview.truncated),
        ])
    }
}

// MARK: - files.copy

@MainActor
private struct FilesCopyHandler: AgentHandler {
    let method = "files.copy"
    let effect: AgentEffect = .change

    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
        let object = try AgentExtrasValidation.object(params)
        let targetPane = try AgentPaneActValidation.optionalString(object, "pane") ?? context.pane
        guard let rawSource = try AgentPaneActValidation.optionalString(object, "source"), !rawSource.isEmpty else {
            throw AgentError(code: "invalid_params", message: "files.copy needs a non-empty source")
        }
        guard let rawDest = try AgentPaneActValidation.optionalString(object, "destination"), !rawDest.isEmpty else {
            throw AgentError(code: "invalid_params", message: "files.copy needs a non-empty destination")
        }
        let overwrite = try AgentPaneActValidation.optionalBool(object, "overwrite") ?? false

        let paneMachine = AgentFilesSupport.paneMachine(paneID: targetPane)
        let sourceMachine = try AgentPaneActValidation.optionalString(object, "source_machine") ?? paneMachine
        let destinationMachine = try AgentPaneActValidation.optionalString(object, "destination_machine") ?? paneMachine

        var grantedCrossMachine = false
        if destinationMachine != paneMachine {
            let label = AgentConsentGate.agentLabel(context)
            let allowed = await AgentFilesSupport.askPerson(
                prompt: AgentConsentGate.Prompt(
                    agent: label,
                    message: "Allow \(label) to copy files to \(destinationMachine)?",
                    pane: targetPane
                )
            )
            guard allowed else {
                throw AgentError(code: "denied", message: "needs_person")
            }
            grantedCrossMachine = true
        }

        guard sourceMachine == "local", destinationMachine == "local" else {
            throw AgentError(code: "unsupported", message: "remote machine copy requires an attached remote transport")
        }

        guard let sourceURL = AgentFilesSupport.resolveURL(rawPath: rawSource, paneID: targetPane),
              let destURL = AgentFilesSupport.resolveURL(rawPath: rawDest, paneID: targetPane)
        else {
            throw AgentError(code: "invalid_params", message: "invalid source or destination path")
        }

        try await Task.detached(priority: .userInitiated) {
            try AgentFilesSupport.copyLocalItem(from: sourceURL, to: destURL, overwrite: overwrite)
        }.value

        var result: [String: JSONValue] = [
            "source": .string(sourceURL.path),
            "destination": .string(destURL.path),
            "source_machine": .string(sourceMachine),
            "destination_machine": .string(destinationMachine),
            "copied": .bool(true),
        ]
        if grantedCrossMachine {
            result["granted"] = .bool(true)
        }
        return .object(result)
    }
}

// MARK: - Support

private enum AgentFilesSupport {
    struct EntryInfo: Sendable {
        let name: String
        let kind: String
        let size: Int64
        let modifiedTimestamp: Double
        let isHidden: Bool
    }

    struct ListingResult: Sendable {
        let entries: [EntryInfo]
        let total: Int
        let truncated: Bool
    }

    struct PreviewResult: Sendable {
        let kind: String
        let size: Int64
        let encoding: String?
        let text: String?
        let truncated: Bool
    }

    @MainActor
    static func paneMachine(paneID: String?) -> String {
        if let paneID, !paneID.isEmpty,
           let resolved = AgentFilesTestHooks.paneMachineResolver?(paneID),
           !resolved.isEmpty
        {
            return resolved
        }
        return "local"
    }

    @MainActor
    static func resolveURL(rawPath: String?, paneID: String?) -> URL? {
        let basePath = paneCwd(paneID: paneID)
        guard let rawPath, !rawPath.isEmpty else {
            return basePath.map { URL(fileURLWithPath: $0, isDirectory: true) }
        }
        let expanded = (rawPath as NSString).expandingTildeInPath
        if expanded.hasPrefix("/") {
            return URL(fileURLWithPath: expanded).standardizedFileURL
        }
        let baseURL = URL(
            fileURLWithPath: basePath ?? FileManager.default.currentDirectoryPath,
            isDirectory: true
        )
        return baseURL.appendingPathComponent(expanded).standardizedFileURL
    }

    @MainActor
    private static func paneCwd(paneID: String?) -> String? {
        let registry = AgentWindowRegistry.shared
        if let paneID, !paneID.isEmpty,
           let host = registry.host(ofPane: paneID),
           let cwd = host.session.agentPaneDetails(paneID: paneID)?.cwd,
           !cwd.isEmpty
        {
            return cwd
        }
        if let key = NSApp.keyWindow,
           let session = registry.session(for: key),
           let selected = session.selectedPaneID,
           let cwd = session.agentPaneDetails(paneID: selected)?.cwd,
           !cwd.isEmpty
        {
            return cwd
        }
        return nil
    }

    @MainActor
    static func askPerson(prompt: AgentConsentGate.Prompt) async -> Bool {
        if let hook = AgentConsentGate.shared.answerPrompt {
            return await hook(prompt)
        }
        let alert = NSAlert()
        alert.messageText = prompt.message
        alert.informativeText = "An agent is acting in daVinci. Only you can allow it."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Allow")
        alert.addButton(withTitle: "Don't Allow")
        let window = AgentWindowRegistry.shared.targetWindow(forPane: prompt.pane)
        guard let window else {
            return alert.runModal() == .alertFirstButtonReturn
        }
        return await withCheckedContinuation { continuation in
            alert.beginSheetModal(for: window) { response in
                continuation.resume(returning: response == .alertFirstButtonReturn)
            }
        }
    }

    static func listDirectory(
        at directory: URL,
        showHidden: Bool,
        filter: String,
        sort: String,
        descending: Bool,
        limit: Int
    ) throws -> ListingResult {
        let manager = FileManager.default
        var isDir: ObjCBool = false
        guard manager.fileExists(atPath: directory.path, isDirectory: &isDir) else {
            throw AgentError(code: "not_found", message: "no such directory")
        }
        guard isDir.boolValue else {
            throw AgentError(code: "invalid_params", message: "path is not a directory")
        }
        let keys: [URLResourceKey] = [
            .isSymbolicLinkKey,
            .isDirectoryKey,
            .isRegularFileKey,
            .fileSizeKey,
            .contentModificationDateKey,
            .isHiddenKey,
        ]
        let urls: [URL]
        do {
            urls = try manager.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: keys,
                options: []
            )
        } catch {
            throw AgentError(code: "internal", message: "directory could not be read")
        }

        var entries: [EntryInfo] = []
        entries.reserveCapacity(urls.count)
        for url in urls {
            let values = try? url.resourceValues(forKeys: Set(keys))
            let kind: String
            if values?.isSymbolicLink == true {
                kind = "symlink"
            } else if values?.isDirectory == true {
                kind = "directory"
            } else if values?.isRegularFile == true {
                kind = "file"
            } else {
                kind = "other"
            }
            let name = url.lastPathComponent
            let hidden = (values?.isHidden == true) || name.hasPrefix(".")
            if !showHidden && hidden { continue }
            if !filter.isEmpty && !name.localizedCaseInsensitiveContains(filter) { continue }
            let size = Int64(values?.fileSize ?? 0)
            let modified = values?.contentModificationDate?.timeIntervalSince1970 ?? 0
            entries.append(EntryInfo(
                name: name,
                kind: kind,
                size: size,
                modifiedTimestamp: modified,
                isHidden: hidden
            ))
        }

        entries.sort { lhs, rhs in
            if lhs.kind == "directory" && rhs.kind != "directory" { return true }
            if lhs.kind != "directory" && rhs.kind == "directory" { return false }
            let order: ComparisonResult
            switch sort {
            case "size":
                if lhs.size != rhs.size {
                    order = lhs.size < rhs.size ? .orderedAscending : .orderedDescending
                } else {
                    order = lhs.name.localizedStandardCompare(rhs.name)
                }
            case "modified":
                if lhs.modifiedTimestamp != rhs.modifiedTimestamp {
                    order = lhs.modifiedTimestamp < rhs.modifiedTimestamp ? .orderedAscending : .orderedDescending
                } else {
                    order = lhs.name.localizedStandardCompare(rhs.name)
                }
            case "kind":
                if lhs.kind != rhs.kind {
                    order = lhs.kind.compare(rhs.kind)
                } else {
                    order = lhs.name.localizedStandardCompare(rhs.name)
                }
            default:
                order = lhs.name.localizedStandardCompare(rhs.name)
            }
            return descending ? order == .orderedDescending : order == .orderedAscending
        }

        let total = entries.count
        let truncated = total > limit
        let sliced = truncated ? Array(entries.prefix(limit)) : entries
        return ListingResult(entries: sliced, total: total, truncated: truncated)
    }

    static func previewFile(at url: URL, maxBytes: Int) throws -> PreviewResult {
        let keys: Set<URLResourceKey> = [
            .isSymbolicLinkKey,
            .isDirectoryKey,
            .isRegularFileKey,
            .fileSizeKey,
        ]
        let values = try? url.resourceValues(forKeys: keys)
        if values?.isSymbolicLink == true {
            return PreviewResult(kind: "symlink", size: 0, encoding: nil, text: nil, truncated: false)
        }
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw AgentError(code: "not_found", message: "no such file or directory")
        }
        if values?.isDirectory == true {
            return PreviewResult(kind: "directory", size: 0, encoding: nil, text: nil, truncated: false)
        }
        guard values?.isRegularFile == true else {
            return PreviewResult(kind: "other", size: 0, encoding: nil, text: nil, truncated: false)
        }

        let size = Int64(values?.fileSize ?? 0)
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: url)
        } catch {
            throw AgentError(code: "internal", message: "file could not be opened for preview")
        }
        defer { try? handle.close() }

        let raw = (try? handle.read(upToCount: maxBytes + 1)) ?? Data()
        let truncated = raw.count > maxBytes
        let bounded = truncated ? raw.prefix(maxBytes) : raw[...]
        if bounded.contains(0) {
            return PreviewResult(kind: "file", size: size, encoding: "binary", text: nil, truncated: truncated)
        }
        guard let text = String(data: Data(bounded), encoding: .utf8) else {
            return PreviewResult(kind: "file", size: size, encoding: "binary", text: nil, truncated: truncated)
        }
        return PreviewResult(kind: "file", size: size, encoding: "utf-8", text: text, truncated: truncated)
    }

    static func copyLocalItem(from source: URL, to destination: URL, overwrite: Bool) throws {
        let manager = FileManager.default
        guard manager.fileExists(atPath: source.path) else {
            throw AgentError(code: "not_found", message: "source file does not exist")
        }
        if manager.fileExists(atPath: destination.path) {
            guard overwrite else {
                throw AgentError(code: "invalid_params", message: "destination already exists")
            }
            do {
                try manager.removeItem(at: destination)
            } catch {
                throw AgentError(code: "internal", message: "could not replace existing destination")
            }
        }
        do {
            try manager.copyItem(at: source, to: destination)
        } catch {
            throw AgentError(code: "internal", message: "copy failed")
        }
    }
}
