import DaVinciKit
import Foundation

@MainActor
enum DirectoryChecks {
    static func run(_ check: (String, Bool) -> Void) {
        hostChecks(check)
        reportChecks(check)
        fallbackChecks(check)
        paneChecks(check)
        fileSystemChecks(check)
    }

    private static func hostChecks(_ check: (String, Bool) -> Void) {
        let host = HostIdentity(hostName: "Studio.Local")
        check("directory: full host matches", host.accepts("studio.local"))
        check("directory: case is ignored", host.accepts("STUDIO.LOCAL"))
        check("directory: short host matches", host.accepts("studio"))
        check("directory: trailing dot matches", host.accepts("studio.local."))
        check("directory: localhost matches", host.accepts("localhost"))
        check("directory: empty authority matches", host.accepts(""))
        check("directory: IPv4 loopback matches", host.accepts("127.0.0.1"))
        check("directory: IPv6 loopback matches", host.accepts("[::1]"))
        check("directory: another host is rejected", !host.accepts("build.example"))
        check("directory: a longer name is rejected", !host.accepts("studio.local.example"))
        check("directory: a short-name impostor is rejected", !host.accepts("studio.evil"))
        check("directory: another loopback is rejected", !host.accepts("127.0.0.2"))
    }

    private static func reportChecks(_ check: (String, Bool) -> Void) {
        let decoded = DirectoryReport.parse("7;file://Studio.Local/tmp/a%20b")
        check("directory: report keeps the host", decoded?.host == "Studio.Local")
        check("directory: report decodes the path", decoded?.path == "/tmp/a b")
        check("directory: report without the 7 prefix", DirectoryReport.parse("file:///tmp")?.path == "/tmp")
        check("directory: empty authority is kept", DirectoryReport.parse("7;file:///tmp")?.host == "")
        check(
            "directory: bracketed IPv6 authority",
            DirectoryReport.parse("7;file://[::1]/tmp")?.host == "[::1]"
        )
        check("directory: report accepts a local host", decoded?.isFor(HostIdentity(hostName: "studio.local")) == true)
        check("directory: report rejects a foreign host", decoded?.isFor(HostIdentity(hostName: "other.local")) == false)
        check("directory: another scheme is rejected", DirectoryReport.parse("7;https://host/tmp") == nil)
        check("directory: a host without a path is rejected", DirectoryReport.parse("7;file://host") == nil)
        check("directory: user info is rejected", DirectoryReport.parse("7;file://user@host/tmp") == nil)
        check("directory: a port is rejected", DirectoryReport.parse("7;file://host:22/tmp") == nil)
        check("directory: a NUL path is rejected", DirectoryReport.parse("7;file://host/tmp%00") == nil)
        check("directory: a bad escape is rejected", DirectoryReport.parse("7;file://host/%zz") == nil)
    }

    private static func fallbackChecks(_ check: (String, Bool) -> Void) {
        let present: Set<String> = ["/", "/Users/test", "/work/project", "/work/project/src"]
        let fallback = DirectoryFallback(home: "/Users/test", isDirectory: { present.contains($0) })

        check("directory: exact path survives", fallback.nearestExisting("/work/project") == "/work/project")
        check(
            "directory: deleted directories walk to the parent",
            fallback.nearestExisting("/work/project/src/gone/deep") == "/work/project/src"
        )
        check("directory: a deleted leaf uses its parent", fallback.nearestExisting("/work/project/gone") == "/work/project")
        check("directory: trailing separators are ignored", fallback.nearestExisting("/work/project///") == "/work/project")
        check("directory: missing source uses home", fallback.nearestExisting(nil) == "/Users/test")
        check("directory: empty source uses home", fallback.nearestExisting("") == "/Users/test")
        check("directory: relative source uses home", fallback.nearestExisting("work/project") == "/Users/test")
        check("directory: a NUL source uses home", fallback.nearestExisting("/work/project\u{0}") == "/Users/test")
        check("directory: root survives", fallback.nearestExisting("/") == "/")
        check("directory: new panes inherit the source", fallback.newPaneDirectory(from: "/work/project") == "/work/project")
        check(
            "directory: new panes fall back from a deleted source",
            fallback.newPaneDirectory(from: "/work/project/src/gone") == "/work/project/src"
        )

        let noHome = DirectoryFallback(home: "/missing", isDirectory: { $0 == "/" })
        check("directory: unavailable home uses root", noHome.nearestExisting(nil) == "/")
    }

    private static func paneChecks(_ check: (String, Bool) -> Void) {
        let host = HostIdentity(hostName: "studio.local")
        let present: Set<String> = ["/", "/home/user", "/work/project"]
        let fallback = DirectoryFallback(home: "/home/user", isDirectory: { present.contains($0) })

        var pane = PaneDirectory(processDirectory: "/work/project")
        check("directory: process cwd is the initial source", pane.current == "/work/project")
        check("directory: new tab uses the process cwd", pane.newPaneDirectory(fallback: fallback) == "/work/project")
        check("directory: new split uses the process cwd", pane.newPaneDirectory(fallback: fallback) == "/work/project")

        check(
            "directory: a foreign report is not accepted",
            !pane.acceptOSC7("7;file://other.local/work/project/src", from: host)
        )
        check("directory: rejection keeps the old source", pane.current == "/work/project")

        check(
            "directory: a local report is accepted",
            pane.acceptOSC7("7;file://studio.local/work/project/src", from: host)
        )
        check("directory: the shell report wins", pane.current == "/work/project/src")
        check(
            "directory: a deleted report falls back to the parent",
            pane.newPaneDirectory(fallback: fallback) == "/work/project"
        )

        check(
            "directory: a local loopback report is accepted",
            pane.acceptOSC7("7;file:///home/user", from: host)
        )
        check("directory: an empty authority is this host", pane.current == "/home/user")

        pane.clearReport()
        check("directory: clearing the report restores the fallback", pane.current == "/work/project")

        var unknown = PaneDirectory()
        check("directory: unknown pane uses home", unknown.newPaneDirectory(fallback: fallback) == "/home/user")
        unknown.setProcessDirectory("/work/project/gone")
        check(
            "directory: a deleted process cwd uses its parent",
            unknown.newPaneDirectory(fallback: fallback) == "/work/project"
        )
    }

    private static func fileSystemChecks(_ check: (String, Bool) -> Void) {
        let manager = FileManager.default
        let base = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("davinci-directory-\(UUID().uuidString)", isDirectory: true)
        let parent = base.appendingPathComponent("project/src", isDirectory: true)
        let deleted = parent.appendingPathComponent("gone", isDirectory: true)
        let file = parent.appendingPathComponent("notes.txt")
        let created = (try? manager.createDirectory(at: deleted, withIntermediateDirectories: true))
            != nil
            && manager.createFile(atPath: file.path, contents: Data())
        defer { try? manager.removeItem(at: base) }
        guard created else {
            check("directory: temporary fixture is created", false)
            return
        }
        check("directory: temporary fixture is created", true)
        try? manager.removeItem(at: deleted)

        let fallback = DirectoryFallback(home: parent.path)
        check(
            "directory: a real deleted directory uses its parent",
            fallback.nearestExisting(deleted.path) == parent.path
        )
        check(
            "directory: a regular file uses its parent",
            fallback.nearestExisting(file.path) == parent.path
        )
        check(
            "directory: a real source survives",
            fallback.newPaneDirectory(from: parent.path) == parent.path
        )
    }
}
