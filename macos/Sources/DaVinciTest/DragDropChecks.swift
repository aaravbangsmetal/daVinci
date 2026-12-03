import AppKit
import DaVinciKit
import Foundation

@MainActor
enum DragDropChecks {
    static func run(_ check: (String, Bool) -> Void) {
        quotingChecks(check)
        fileChecks(check)
        sessionChecks(check)
        coordinatorChecks(check)
        pasteboardChecks(check)
    }

    private static func quotingChecks(_ check: (String, Bool) -> Void) {
        check("drag: safe path stays bare", ShellQuoting.quote("src/main.zig") == "src/main.zig")
        check("drag: space is quoted", ShellQuoting.quote("a b") == "'a b'")
        check("drag: empty is an empty word", ShellQuoting.quote("") == "''")
        check("drag: single quote is escaped", ShellQuoting.quote("it's") == "'it'\\''s'")
        check("drag: dollar is quoted", ShellQuoting.quote("$HOME") == "'$HOME'")
        check("drag: newline is quoted", ShellQuoting.quote("a\nb") == "'a\nb'")
        check("drag: backslash is literal", ShellQuoting.quote("a\\b") == "'a\\b'")
        check("drag: non-ascii is quoted", ShellQuoting.quote("café") == "'café'")
        check("drag: joined quotes each word", ShellQuoting.joined(["a b", "c"]) == "'a b' c")
        check("drag: joined empty list", ShellQuoting.joined([]) == "")
    }

    private static func fileChecks(_ check: (String, Bool) -> Void) {
        let local = URL(fileURLWithPath: "/tmp/a b.txt")
        let remote = URL(string: "https://example.com/x")!
        check("drag: file path survives", DroppedFiles.paths(from: [local]) == ["/tmp/a b.txt"])
        check("drag: remote url is ignored", DroppedFiles.paths(from: [local, remote]) == ["/tmp/a b.txt"])
        check(
            "drag: files become one quoted list",
            DroppedFiles.quotedText(for: [
                URL(fileURLWithPath: "/tmp/a b.txt"),
                URL(fileURLWithPath: "/tmp/c"),
            ]) == "'/tmp/a b.txt' /tmp/c"
        )
        check("drag: only remote files yields nil", DroppedFiles.quotedText(for: [remote]) == nil)
        check("drag: empty file list yields nil", DroppedFiles.quotedText(for: []) == nil)
    }

    private static let pane = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    private static let tab = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
    private static let window = UUID(uuidString: "00000000-0000-0000-0000-000000000003")!
    private static let otherPane = UUID(uuidString: "00000000-0000-0000-0000-000000000004")!

    private static var drag: PaneDrag {
        PaneDrag(pane: pane, sourceTab: tab, sourceWindow: window)
    }

    private static func sessionChecks(_ check: (String, Bool) -> Void) {
        var cancelled = DragSession()
        cancelled.begin(.pane(drag))
        cancelled.hover(.split(pane: otherPane, placement: .trailing))
        cancelled.leaveTarget()
        cancelled.cancel()
        check("drag: cancel clears the payload", !cancelled.isDragging)
        check("drag: cancel yields no operation", cancelled.commit(accepted: true) == nil)

        var accepted = DragSession()
        accepted.begin(.pane(drag))
        accepted.hover(.split(pane: otherPane, placement: .trailing))
        check(
            "drag: accepted move commits once",
            accepted.commit(accepted: true) == .movePane(drag, to: .split(pane: otherPane, placement: .trailing))
        )
        check("drag: commit clears the session", !accepted.isDragging)

        var rejected = DragSession()
        rejected.begin(.pane(drag))
        rejected.hover(.tab(tab: tab))
        check("drag: rejected drop yields no operation", rejected.commit(accepted: false) == nil)
        check("drag: rejected drop clears the session", !rejected.isDragging)

        var noTarget = DragSession()
        noTarget.begin(.pane(drag))
        check("drag: drop without hover yields no operation", noTarget.commit(accepted: true) == nil)

        var files = DragSession()
        files.begin(.files([URL(fileURLWithPath: "/tmp/a b.txt")]))
        files.hover(.split(pane: otherPane, placement: .center))
        check(
            "drag: files insert quoted paths",
            files.commit(accepted: true) == .insertPaths("'/tmp/a b.txt'", intoPane: otherPane)
        )

        var filesToTab = DragSession()
        filesToTab.begin(.files([URL(fileURLWithPath: "/tmp/a")]))
        filesToTab.hover(.tab(tab: tab))
        check("drag: files need a pane target", filesToTab.commit(accepted: true) == nil)
    }

    private static func coordinatorChecks(_ check: (String, Bool) -> Void) {
        let host = FakeHost()
        let coordinator = DragCoordinator(host: host)

        coordinator.begin(.pane(drag))
        coordinator.hover(.split(pane: otherPane, placement: .leading))
        coordinator.leaveTarget()
        coordinator.cancel()
        check("drag: cancelled coordinator moves nothing", host.moves.isEmpty && host.inserts.isEmpty)
        check("drag: cancelled coordinator is idle", !coordinator.isDragging)

        coordinator.begin(.pane(drag))
        coordinator.hover(.split(pane: otherPane, placement: .leading))
        coordinator.cancel()
        check("drag: cancel over a target moves nothing", host.moves.isEmpty && host.inserts.isEmpty)
        check("drag: cancel over a target forgets it", coordinator.hoveredTarget == nil)

        host.acceptsMoves = false
        coordinator.begin(.pane(drag))
        check("drag: hover reports rejection", !coordinator.hover(.window(window: window)))
        check("drag: rejected drop applies nothing", !coordinator.drop() && host.moves.isEmpty)
        check("drag: rejected drop ends the drag", !coordinator.isDragging)

        host.acceptsMoves = true
        coordinator.begin(.pane(drag))
        check("drag: hover reports acceptance", coordinator.hover(.window(window: window)))
        check("drag: accepted drop applies once", coordinator.drop())
        check("drag: accepted drop moves once", host.moves.count == 1)
        check(
            "drag: accepted drop uses the hovered target",
            host.moves.first?.1 == .window(window: window)
        )
        check("drag: accepted drop ends the drag", !coordinator.isDragging)

        coordinator.begin(.pane(drag))
        check("drag: drop can name its target", coordinator.drop(on: .newTab(window: window)))
        check("drag: named target moves once", host.moves.count == 2)

        let file = URL(fileURLWithPath: "/tmp/a b.txt")
        check("drag: file drag with no files is refused", !coordinator.begin(.files([])))
        coordinator.begin(.files([file]))
        check("drag: files hover a pane", coordinator.hover(.split(pane: otherPane, placement: .center)))
        check("drag: files drop inserts once", coordinator.drop())
        check("drag: inserted text is quoted", host.inserts.first?.0 == "'/tmp/a b.txt'")
        check("drag: inserted into the hovered pane", host.inserts.first?.1 == otherPane)

        coordinator.begin(.files([file]))
        check("drag: files reject a tab target", !coordinator.hover(.tab(tab: tab)))
        check("drag: files into a tab apply nothing", !coordinator.drop(on: .tab(tab: tab)))
        check("drag: files into a tab insert nothing", host.inserts.count == 1)

        host.acceptsFiles = false
        coordinator.begin(.files([file]))
        check(
            "drag: rejected file hover reports rejection",
            !coordinator.hover(.split(pane: otherPane, placement: .center))
        )
        check("drag: rejected file drop applies nothing", !coordinator.drop())
        check("drag: rejected file drop inserts nothing", host.inserts.count == 1)
        host.acceptsFiles = true
    }

    private static func makePasteboard() -> NSPasteboard {
        NSPasteboard(name: NSPasteboard.Name("davinci.drag.tests.\(UUID().uuidString)"))
    }

    private static func pasteboardChecks(_ check: (String, Bool) -> Void) {
        let pasteboard = makePasteboard()
        check("drag: pane writes to the pasteboard", DragPasteboard.write(pane: drag, to: pasteboard))
        check("drag: pane round-trips", DragPasteboard.readPane(from: pasteboard) == drag)
        check("drag: pane payload wins", DragPasteboard.payload(from: pasteboard) == .pane(drag))

        pasteboard.clearContents()
        pasteboard.setString("davinci-pane/1/not-a-uuid", forType: DragPasteboard.paneType)
        check("drag: malformed pane is ignored", DragPasteboard.readPane(from: pasteboard) == nil)
        check("drag: malformed payload is nil", DragPasteboard.payload(from: pasteboard) == nil)

        pasteboard.clearContents()
        pasteboard.setString(
            "davinci-pane/1/" + String(repeating: "a", count: 300),
            forType: DragPasteboard.paneType
        )
        check("drag: oversized pane is ignored", DragPasteboard.readPane(from: pasteboard) == nil)

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("davinci-drag-\(UUID().uuidString)")
        let file = directory.appendingPathComponent("a b.txt")
        let made = (try? FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )) != nil && FileManager.default.createFile(atPath: file.path, contents: Data())
        defer { try? FileManager.default.removeItem(at: directory) }
        check("drag: temp file exists", made)

        let filePasteboard = makePasteboard()
        check(
            "drag: files write to the pasteboard",
            DragPasteboard.write(files: [file], to: filePasteboard)
        )
        let readBack = DragPasteboard.readFiles(from: filePasteboard)
        check("drag: file url round-trips", readBack.map(\.path) == [file.path])
        check("drag: file payload reads", DragPasteboard.payload(from: filePasteboard) == .files([file]))
    }
}

@MainActor
private final class FakeHost: PaneDragHost {
    var acceptsMoves = true
    var acceptsFiles = true
    private(set) var moves: [(PaneDrag, PaneDropTarget)] = []
    private(set) var inserts: [(String, UUID)] = []

    func canMovePane(_ drag: PaneDrag, to target: PaneDropTarget) -> Bool {
        acceptsMoves
    }

    func movePane(_ drag: PaneDrag, to target: PaneDropTarget) {
        moves.append((drag, target))
    }

    func canInsertPaths(into pane: UUID) -> Bool {
        acceptsFiles
    }

    func insertPaths(_ text: String, into pane: UUID) {
        inserts.append((text, pane))
    }
}
