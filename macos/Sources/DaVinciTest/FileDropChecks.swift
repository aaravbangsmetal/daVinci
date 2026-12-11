import AppKit
@testable import DaVinciKit
import Foundation

/// A file dropped on a pane must land in that pane as one shell-quoted paste.
/// These checks drive the same methods the AppKit drag destination calls.
@MainActor
enum FileDropChecks {
    static func run(_ check: (String, Bool) -> Void) {
        registrationChecks(check)
        pathChecks(check)
        refusalChecks(check)
        focusChecks(check)
    }

    private static func makePane(attached: Bool = true) -> TerminalPaneView? {
        guard let client = try? DavinciClient(onWake: {}) else { return nil }
        let pane = TerminalPaneView(client: client)
        if attached {
            pane.begin(streamID: 1)
        }
        return pane
    }

    private static func registrationChecks(_ check: (String, Bool) -> Void) {
        guard let pane = makePane() else {
            check("file drop: a pane allocates without a daemon", false)
            return
        }
        check(
            "file drop: the pane registers public.file-url",
            pane.registeredDraggedTypes.contains(.fileURL)
        )
        check(
            "file drop: the pane accepts the system file type",
            NSPasteboard.PasteboardType.fileURL.rawValue == "public.file-url"
        )
    }

    private static func pathChecks(_ check: (String, Bool) -> Void) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("davinci-drop-\(UUID().uuidString)", isDirectory: true)
        let folder = directory.appendingPathComponent("My Folder", isDirectory: true)
        let first = folder.appendingPathComponent("My File.png")
        let second = directory.appendingPathComponent("notes.txt")
        let made = (try? FileManager.default.createDirectory(
            at: folder,
            withIntermediateDirectories: true
        )) != nil
            && FileManager.default.createFile(atPath: first.path, contents: Data())
            && FileManager.default.createFile(atPath: second.path, contents: Data())
        defer { try? FileManager.default.removeItem(at: directory) }
        check("file drop: temporary files exist", made)
        guard made, let pane = makePane() else {
            check("file drop: a pane allocates for path checks", false)
            return
        }

        let oneFile = pane.droppedPathsText(for: [first])
        check(
            "file drop: one file yields its quoted absolute path",
            oneFile == ShellQuoting.quote(first.path)
        )
        check("file drop: one file is accepted", pane.performFileDrop([first]))
        check(
            "file drop: one file pastes through the paste sink",
            oneFile != nil && pane.lastPasteChunkCount > 0
        )

        let twoFiles = pane.droppedPathsText(for: [first, second])
        check(
            "file drop: two files yield two quoted paths",
            twoFiles == ShellQuoting.quote(first.path) + " " + ShellQuoting.quote(second.path)
        )
        check("file drop: two files are accepted", pane.performFileDrop([first, second]))
        check(
            "file drop: two files paste through the paste sink",
            twoFiles != nil && pane.lastPasteChunkCount > 0
        )

        let oneFolder = pane.droppedPathsText(for: [folder])
        check(
            "file drop: a folder yields its quoted path",
            oneFolder == ShellQuoting.quote(folder.path)
        )
        check("file drop: a folder is accepted", pane.performFileDrop([folder]))
        check(
            "file drop: a folder pastes through the paste sink",
            oneFolder != nil && pane.lastPasteChunkCount > 0
        )
    }

    private static func refusalChecks(_ check: (String, Bool) -> Void) {
        guard let pane = makePane() else {
            check("file drop: a pane allocates for refusal checks", false)
            return
        }

        let remote = URL(string: "https://example.com/file.png")!
        check("file drop: a web URL yields no text", pane.droppedPathsText(for: [remote]) == nil)
        check("file drop: a web URL drops nothing", !pane.performFileDrop([remote]))
        check("file drop: a web URL pastes nothing", pane.lastPasteChunkCount == 0)

        check("file drop: an empty drop yields no text", pane.droppedPathsText(for: []) == nil)
        check("file drop: an empty drop drops nothing", !pane.performFileDrop([]))
        check("file drop: an empty drop pastes nothing", pane.lastPasteChunkCount == 0)

        guard let unattached = makePane(attached: false) else {
            check("file drop: an unattached pane allocates", false)
            return
        }
        let file = URL(fileURLWithPath: "/tmp/a.txt")
        check("file drop: a pane with no stream yields no text", unattached.droppedPathsText(for: [file]) == nil)
        check("file drop: a pane with no stream drops nothing", !unattached.performFileDrop([file]))
    }

    private static func focusChecks(_ check: (String, Bool) -> Void) {
        guard let pane = makePane() else {
            check("file drop: a pane allocates for focus checks", false)
            return
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 320),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        let container = NSView(frame: window.contentLayoutRect)
        window.contentView = container
        container.addSubview(pane)
        pane.frame = container.bounds
        window.makeFirstResponder(nil)
        check("file drop: the pane is not focused before the drop", window.firstResponder !== pane)

        check(
            "file drop: the drop is accepted",
            pane.performFileDrop([URL(fileURLWithPath: "/tmp/a b.txt")])
        )
        check("file drop: the drop focuses the pane", window.firstResponder === pane)
        window.orderOut(nil)
    }
}
