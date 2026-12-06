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
    }
}
