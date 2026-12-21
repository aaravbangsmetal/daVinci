import Foundation

/// Contextual phrases handed to the speech recognizer for the next request.
/// Every hint is read live from the app: the action catalog's titles, the
/// config schema's enum values, live pane titles and running programs, the
/// agent names the config defines, and the current branch of each open
/// working directory. There is no word list in code.
@MainActor
public enum SpeechHintProvider {
    /// Bounds so a busy workspace cannot grow the hint list without limit.
    public static let maximumHints = 400
    public static let maximumHintLength = 80

    public static func collect(config: AskConfig? = nil) async -> [String] {
        let live = AgentWindowRegistry.shared.configuration()
        var hints = catalogHints(ask: config ?? live.ask, agentNames: Array(live.agentCommands.keys))
        let liveFacts = liveFacts()
        hints.append(contentsOf: liveFacts.titles)
        let branches = await worktreeBranches(cwds: liveFacts.cwds)
        hints.append(contentsOf: branches)
        return normalized(hints)
    }

    /// The hints that need no window: catalog titles, schema enum values and
    /// configured agent names.
    public static func staticHints(config: AppConfig) -> [String] {
        catalogHints(ask: config.ask, agentNames: Array(config.agentCommands.keys))
    }

    private static func catalogHints(ask: AskConfig, agentNames: [String]) -> [String] {
        var hints: [String] = []
        hints.append(contentsOf: ShortcutAction.allCases.map(\.title))
        for entry in ConfigSchema.entries {
            if let values = entry.values {
                hints.append(contentsOf: values)
            }
        }
        hints.append(contentsOf: agentNames)
        return hints
    }

    /// Pane titles, window titles and running program names, read from the
    /// live sessions, plus each unique working directory to ask git for its
    /// branch.
    public static func liveFacts() -> (titles: [String], cwds: [String]) {
        var titles: [String] = []
        var cwds: [String] = []
        for (window, session) in AgentWindowRegistry.shared.entries {
            if !window.title.isEmpty { titles.append(window.title) }
            titles.append(contentsOf: session.sessionNames)
            for tab in session.tabs {
                for paneID in tab.paneIDs {
                    guard let details = session.agentPaneDetails(paneID: paneID) else { continue }
                    if !details.title.isEmpty { titles.append(details.title) }
                    if let program = details.program, !program.isEmpty {
                        titles.append(program)
                    }
                    if let cwd = details.cwd, !cwd.isEmpty, !cwds.contains(cwd) {
                        cwds.append(cwd)
                    }
                }
            }
        }
        return (titles, Array(cwds.prefix(8)))
    }

    /// The branch checked out in each directory, for open worktrees. Git runs
    /// off the main actor; a directory that is not a repository yields
    /// nothing.
    public static func worktreeBranches(cwds: [String]) async -> [String] {
        guard !cwds.isEmpty else { return [] }
        return await Task.detached(priority: .utility) { () -> [String] in
            var branches: [String] = []
            for cwd in cwds {
                guard let branch = branch(at: cwd), !branch.isEmpty else { continue }
                if !branches.contains(branch) { branches.append(branch) }
            }
            return branches
        }.value
    }

    nonisolated private static func branch(at cwd: String) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", cwd, "rev-parse", "--abbrev-ref", "HEAD"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return nil
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        let name = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name == "HEAD" ? nil : name
    }

    static func normalized(_ hints: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for raw in hints {
            let text = raw
                .replacingOccurrences(of: "\u{2014}", with: " ")
                .replacingOccurrences(of: "\u{2026}", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, text.count <= maximumHintLength else { continue }
            let key = text.lowercased()
            guard seen.insert(key).inserted else { continue }
            result.append(text)
            if result.count >= maximumHints { break }
        }
        return result
    }
}
