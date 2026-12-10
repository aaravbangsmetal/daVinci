import DaVinciKit
import Foundation
import Workspace

/// Display names and titles for pane header lines come from the program and
/// its metadata, never a table.
enum PaneProgramChecks {
    static func run(_ check: (String, Bool) -> Void) {
        let namer = PaneProgramNamer()
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("davinci-program-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }

        let package = root.appendingPathComponent("node_modules/@acme/code-helper")
        let bin = package.appendingPathComponent("bin")
        try? FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try? Data(#"{"name":"@acme/code-helper"}"#.utf8).write(to: package.appendingPathComponent("package.json"))
        let packaged = PaneProgramInfo(name: "node", executable: bin.appendingPathComponent("cli").path)
        check("program: package name becomes a display name",
              namer.displayName(for: packaged, readsFiles: true) == "Code Helper")
        check("program: a remote path is never read",
              namer.displayName(for: packaged, readsFiles: false) == "node")

        let app = root.appendingPathComponent("Sample.app/Contents")
        let macos = app.appendingPathComponent("MacOS")
        try? FileManager.default.createDirectory(at: macos, withIntermediateDirectories: true)
        let plist: [String: Any] = ["CFBundleName": "Sample", "CFBundleDisplayName": "Sample Studio"]
        (plist as NSDictionary).write(to: app.appendingPathComponent("Info.plist"), atomically: true)
        let bundled = PaneProgramInfo(name: "sample", executable: macos.appendingPathComponent("sample").path)
        check("program: bundle display name wins",
              namer.displayName(for: bundled, readsFiles: true) == "Sample Studio")

        let shell = PaneProgramInfo(name: "zsh", executable: "/bin/zsh", cwd: "/tmp")
        check("program: a shell keeps its own name", namer.displayName(for: shell, readsFiles: true) == "zsh")

        let versioned = PaneProgramInfo(name: "2.1.3", executable: "/opt/tool/versions/2.1.3")
        check("program: a version-named binary uses its folder",
              namer.displayName(for: versioned, readsFiles: false) == "tool")
        let titled = PaneProgramInfo(name: "2.1.3", executable: "/opt/tool/versions/2.1.3", title: "Tool Pro")
        check("program: a title stands in for an unusable name",
              namer.displayName(for: titled, readsFiles: false) == "Tool Pro")

        let hostile = PaneProgramInfo(name: "vim\u{1b}[31m\n", title: String(repeating: "x", count: 500))
        check("program: control characters are removed", hostile.name == "vim[31m")
        check("program: titles are bounded", (hostile.title?.count ?? 0) <= 128)
        check("program: empty answers stay empty", namer.displayName(for: PaneProgramInfo(), readsFiles: true) == nil)

        titleChecks(check)
        sanitizeChecks(check)
        mergeChecks(check)
        progressChecks(check)
        exitChecks(check, namer: namer)
    }

    /// The title states, in their order of precedence.
    private static func titleChecks(_ check: (String, Bool) -> Void) {
        let home = "/Users/person"
        let renamed = PaneTitle(
            explicitName: "build",
            programName: "zsh",
            cwd: home + "/code/daVinci",
            home: home
        )
        check("pane title: a rename wins", renamed.title == "build")
        check("pane title: the directory is still the subtitle", renamed.directory == "~/code/daVinci")

        let programTitle = PaneTitle(
            explicitName: nil,
            programTitle: "deploy — api",
            programName: "node",
            cwd: home + "/code",
            home: home
        )
        check("pane title: the program's title wins", programTitle.title == "deploy — api")
        check("pane title: a program title has no subtitle", programTitle.directory == nil)

        let renameBeatsTitle = PaneTitle(
            explicitName: "build",
            programTitle: "deploy",
            programName: "node",
            cwd: nil,
            home: home
        )
        check("pane title: a rename beats the program's title", renameBeatsTitle.title == "build")

        let program = PaneTitle(
            explicitName: nil,
            programName: "vim",
            cwd: home + "/code",
            home: home
        )
        check("pane title: the program beats the directory", program.title == "vim")
        check("pane title: the home path is shortened", program.directory == "~/code")

        let directory = PaneTitle(
            explicitName: nil,
            programName: nil,
            cwd: home + "/code/daVinci/",
            home: home
        )
        check("pane title: the directory name stands in", directory.title == "daVinci")
        check("pane title: the full path is the subtitle", directory.directory == "~/code/daVinci/")

        let empty = PaneTitle(explicitName: nil, programName: nil, cwd: nil, home: home)
        check("pane title: the first answer is empty, never a placeholder", empty.title.isEmpty)
        check("pane title: the empty title has no subtitle", empty.directory == nil && empty.fullPath == nil)

        let root = PaneTitle(explicitName: nil, programName: nil, cwd: "/", home: home)
        check("pane title: the root keeps its slash", root.title == "/")

        let blank = PaneTitle(explicitName: "  ", programName: "zsh", cwd: nil, home: home)
        check("pane title: a blank rename falls through", blank.title == "zsh")

        let casedRename = PaneTitle(explicitName: "Deploy", programName: "zsh", cwd: nil, home: home)
        check("pane title: a rename keeps its case", casedRename.title == "Deploy")

        let control = PaneTitle(explicitName: nil, programName: "vi\u{1b}m\n", cwd: nil, home: home)
        check("pane title: program control characters are removed", control.title == "vim")

        let long = PaneTitle(
            explicitName: nil,
            programName: String(repeating: "x", count: 500),
            cwd: nil,
            home: home
        )
        check("pane title: a program name is bounded", long.title.count == 128)
    }

    /// A program title is untrusted text: controls and bidi overrides never
    /// reach the header, whitespace collapses, and the length is bounded.
    private static func sanitizeChecks(_ check: (String, Bool) -> Void) {
        let info = PaneProgramInfo(
            title: "  \u{1b}[31mdeploy\u{202E}  api\n\tnow  "
        )
        check(
            "title: controls are dropped and space collapses",
            info.title == "[31mdeploy api now"
        )

        let bidi = PaneProgramInfo(title: "a\u{2066}b\u{2069}c")
        check("title: bidi overrides are dropped", bidi.title == "abc")

        let blank = PaneProgramInfo(title: " \n\t ")
        check("title: a blank title is absent", blank.title == nil)

        let long = PaneProgramInfo(title: String(repeating: "x", count: 500))
        check("title: the length is the token's", long.title?.count == DesignTokens.Limit.paneTitle)
    }

    /// A later answer replaces a name only when it describes a live program.
    private static func mergeChecks(_ check: (String, Bool) -> Void) {
        let shell = PaneProgramInfo(name: "zsh", executable: "/bin/zsh", cwd: "/tmp")
        let empty = PaneProgramInfo(cwd: "/tmp")
        check("program: an empty answer keeps the last name",
              shell.merged(with: empty) == shell)
        check("program: a title alone is not a live program",
              !PaneProgramInfo(title: "notes").hasProgramFacts)
        let program = PaneProgramInfo(name: "make", executable: "/usr/bin/make", title: "build", progress: .init(state: .normal, percent: 40))
        check("program: a real answer replaces the last facts",
              shell.merged(with: program) == program)
        let shellReturns = PaneProgramInfo(name: "zsh", executable: "/bin/zsh", cwd: "/tmp")
        check("program: the shell's answer drops the program's title",
              shellReturns.merged(with: shellReturns).title == nil
                && program.merged(with: shellReturns) == shellReturns)
    }

    /// Progress comes only from the program's own report.
    private static func progressChecks(_ check: (String, Bool) -> Void) {
        let normal = PaneProgramInfo(result: [
            "name": "tool",
            "progress": ["state": "normal", "percent": 40],
        ])
        check("progress: a normal report carries its percent",
              normal.progress == WorkspacePaneProgress(state: .normal, percent: 40))

        let clamped = PaneProgramInfo(result: [
            "progress": ["state": "normal", "percent": 240],
        ])
        check("progress: the percent is clamped", clamped.progress?.percent == 100)

        let negative = PaneProgramInfo(result: [
            "progress": ["state": "paused", "percent": -4],
        ])
        check("progress: a negative percent becomes zero", negative.progress?.percent == 0)

        let indeterminate = PaneProgramInfo(result: [
            "progress": ["state": "indeterminate"],
        ])
        check("progress: indeterminate needs no percent",
              indeterminate.progress == WorkspacePaneProgress(state: .indeterminate))

        let unknown = PaneProgramInfo(result: [
            "progress": ["state": "sidebar", "percent": 10],
        ])
        check("progress: an unknown state is absent", unknown.progress == nil)

        let malformed = PaneProgramInfo(result: [
            "progress": "normal",
        ])
        check("progress: a non-object is absent", malformed.progress == nil)

        check("progress: a pane with no report has none", PaneProgramInfo().progress == nil)
    }

    /// A program that exits leaves its last title behind; the header must not
    /// keep showing a program that is no longer running.
    private static func exitChecks(_ check: (String, Bool) -> Void, namer: PaneProgramNamer) {
        let stale = PaneProgramInfo(title: "notes")
        check(
            "program: a title without a live process is not a name",
            namer.displayName(for: stale, readsFiles: false) == nil
        )
        let directory = PaneTitle(
            explicitName: nil,
            programName: namer.displayName(for: stale, readsFiles: false),
            cwd: "/tmp/project",
            home: "/Users/person"
        )
        check("program: an exit falls back to the directory", directory.title == "project")
        let empty = PaneTitle(
            explicitName: nil,
            programName: namer.displayName(for: PaneProgramInfo(), readsFiles: false),
            cwd: nil,
            home: "/Users/person"
        )
        check("program: an exit without a directory stays empty", empty.title.isEmpty)
    }
}
