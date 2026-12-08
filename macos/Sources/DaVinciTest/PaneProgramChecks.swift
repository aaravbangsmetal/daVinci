import DaVinciKit
import Foundation

/// Display names for pane title lines come from metadata, never a table.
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
        exitChecks(check, namer: namer)
    }

    /// The four pane title states, in their order of precedence.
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

        let starting = PaneTitle(explicitName: nil, programName: nil, cwd: nil, home: home)
        check("pane title: nothing known starts neutrally", starting.title == "Starting…")
        check(
            "pane title: the starting state has no subtitle",
            starting.directory == nil && starting.fullPath == nil
        )
        check("pane title: the starting state is not a session fallback", PaneTitle.starting != TabTitle.fallback)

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
        let starting = PaneTitle(
            explicitName: nil,
            programName: namer.displayName(for: PaneProgramInfo(), readsFiles: false),
            cwd: nil,
            home: "/Users/person"
        )
        check("program: an exit without a directory starts neutrally", starting.title == "Starting…")
    }
}
