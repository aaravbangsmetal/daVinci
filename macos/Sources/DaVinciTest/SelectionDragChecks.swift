import AppKit
import DaVinciKit
import Foundation
import Input

/// Dragging a selection out of a pane: one AppKit session carrying only the
/// selected text, no source file, no change when the drag is cancelled, and a
/// press anywhere else still selecting. These checks drive the same mouse
/// methods AppKit calls on the view, with a stand-in drag source so they need
/// no daemon.
@MainActor
enum SelectionDragChecks {
    static func run(_ check: (String, Bool) -> Void) {
        hitTestChecks(check)
        payloadChecks(check)
        previewChecks(check)
        gestureChecks(check)
    }

    // MARK: - Selection hit test

    private static func line(_ id: UInt64, _ text: String, wrapped: Bool = false) -> TerminalLine {
        TerminalLine(id: LineID(id), text: text, isWrapped: wrapped, semantic: .output)
    }

    private static func point(_ id: UInt64, _ column: Int) -> SelectionPoint {
        SelectionPoint(line: LineID(id), column: column)
    }

    private static func hitTestChecks(_ check: (String, Bool) -> Void) {
        let lines = [line(1, "alpha beta"), line(2, "gamma delta"), line(3, "epsilon")]
        var model = SelectionModel()
        check(
            "selection drag: an empty selection contains nothing",
            !model.contains(point(1, 0), in: lines)
        )

        model.begin(at: point(1, 2))
        check(
            "selection drag: a bare press (no range) contains nothing",
            !model.contains(point(1, 2), in: lines)
        )

        model.extend(to: point(2, 5))
        check("selection drag: the first selected cell is inside", model.contains(point(1, 2), in: lines))
        check("selection drag: a cell on a middle row is inside", model.contains(point(2, 0), in: lines))
        check("selection drag: the last selected cell is inside", model.contains(point(2, 4), in: lines))
        check(
            "selection drag: the cell at the focus boundary is outside",
            !model.contains(point(2, 5), in: lines)
        )
        check(
            "selection drag: a cell before the start on the first row is outside",
            !model.contains(point(1, 1), in: lines)
        )
        check("selection drag: an unselected row is outside", !model.contains(point(3, 0), in: lines))
        check(
            "selection drag: a row that left retained history is outside",
            !model.contains(point(9, 0), in: lines)
        )
        check(
            "selection drag: an end that left retained history contains nothing",
            !model.contains(point(1, 2), in: [line(1, "alpha beta")])
        )

        var block = SelectionModel()
        block.begin(at: point(1, 2), clickCount: 1, modifiers: .block, in: lines)
        block.extend(to: point(2, 5))
        check("selection drag: a block selection contains its rectangle", block.contains(point(2, 3), in: lines))
        check(
            "selection drag: a block selection excludes the columns left of it",
            !block.contains(point(2, 0), in: lines)
        )
    }

    // MARK: - Payload

    private static func payloadChecks(_ check: (String, Bool) -> Void) {
        check(
            "selection drag: no text makes no drag item",
            SelectionDrag.draggingItem(for: "", at: .zero) == nil
        )
        let text = "line one\nline two with  spaces\t\u{1F600}"
        guard let item = SelectionDrag.draggingItem(for: text, at: NSPoint(x: 10, y: 30)) else {
            check("selection drag: selected text makes a drag item", false)
            return
        }
        check("selection drag: selected text makes a drag item", true)
        check(
            "selection drag: the writer is the selected text, unchanged",
            (item.item as? NSString) as String? == text
        )
        check(
            "selection drag: the preview hangs below and right of the pointer",
            abs(item.draggingFrame.minX - 10) < 0.001 && abs(item.draggingFrame.maxY - 30) < 0.001
        )

        let pasteboard = NSPasteboard.withUniqueName()
        pasteboard.clearContents()
        let wrote = (item.item as? NSPasteboardWriting).map { pasteboard.writeObjects([$0]) } ?? false
        defer { pasteboard.clearContents() }
        check("selection drag: the item writes to a pasteboard", wrote)
        let types = Set((pasteboard.types ?? []).map(\.rawValue))
        check(
            "selection drag: the pasteboard carries plain text",
            types.contains(NSPasteboard.PasteboardType.string.rawValue)
                && pasteboard.string(forType: .string) == text
        )
        check(
            "selection drag: no file URL is offered",
            !types.contains(NSPasteboard.PasteboardType.fileURL.rawValue)
                && DragPasteboard.readFiles(from: pasteboard).isEmpty
        )
        check(
            "selection drag: no file promise is offered, so no source file is made",
            !types.contains { $0.localizedCaseInsensitiveContains("promise") }
        )
    }

    private static func previewChecks(_ check: (String, Bool) -> Void) {
        check(
            "selection drag: a short selection previews unchanged",
            SelectionDrag.previewText(for: "ls -la\ntotal 0") == "ls -la\ntotal 0"
        )
        let tall = (1...20).map { "row \($0)" }.joined(separator: "\n")
        let tallLines = SelectionDrag.previewText(for: tall).split(separator: "\n")
        check(
            "selection drag: a tall selection previews its head and an ellipsis",
            tallLines.count == SelectionDrag.previewMaxLines + 1
                && tallLines.last == "\u{2026}"
                && tallLines.first == "row 1"
        )
        let wide = String(repeating: "x", count: 500)
        check(
            "selection drag: a wide line is cut to the preview width",
            SelectionDrag.previewText(for: wide).count == SelectionDrag.previewMaxColumns
                && SelectionDrag.previewText(for: wide).hasSuffix("\u{2026}")
        )
        let taller = (1...200).map { "row \($0)" }.joined(separator: "\n")
        let image = SelectionDrag.previewImage(for: tall)
        check(
            "selection drag: the preview image has a size and does not grow with the selection",
            image.size.width > 0 && image.size.height > 0
                && image.size.height == SelectionDrag.previewImage(for: taller).size.height
        )
    }

    // MARK: - Gesture

    private static let cell: CGFloat = 10
    private static let columns = 10
    private static let rows = 4

    /// Everything one gesture needs: a bare input view over a 10 x 4 grid of
    /// 10-point cells, a selection covering row 0, columns 2 to 5, and sinks
    /// that record what reaches the terminal.
    private struct Rig {
        let view: TerminalInputView
        let source: StubDragSource
        let selection: RecordingSelectionSink
        let mouse: RecordingMouseSink
        let sessions: SessionLog
    }

    private static func makeRig(text: String? = "selected text") -> Rig {
        let bounds = CGRect(
            x: 0,
            y: 0,
            width: CGFloat(columns) * cell,
            height: CGFloat(rows) * cell
        )
        let geometry = TerminalMouseGeometry(
            bounds: bounds,
            columns: columns,
            rows: rows,
            cellWidth: cell,
            cellHeight: cell
        )
        let view = TerminalInputView(frame: bounds)
        view.mouseGeometryProvider = { geometry }
        let source = StubDragSource(text: text)
        let selection = RecordingSelectionSink()
        let mouse = RecordingMouseSink()
        let sessions = SessionLog()
        view.selectionDragSource = source
        view.selectionSink = selection
        view.mouseSink = mouse
        view.selectionDragStarter = { item, _ in sessions.items.append(item) }
        return Rig(view: view, source: source, selection: selection, mouse: mouse, sessions: sessions)
    }

    /// A point in the middle of the cell, in the view's y-up coordinates.
    private static func center(column: Int, row: Int) -> CGPoint {
        CGPoint(
            x: (CGFloat(column) + 0.5) * cell,
            y: CGFloat(rows - row) * cell - cell / 2
        )
    }

    private static func event(
        _ type: NSEvent.EventType,
        at point: CGPoint,
        clickCount: Int = 1,
        modifiers: NSEvent.ModifierFlags = []
    ) -> NSEvent {
        guard let event = NSEvent.mouseEvent(
            with: type,
            location: point,
            modifierFlags: modifiers,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            eventNumber: 0,
            clickCount: clickCount,
            pressure: 1
        ) else {
            fatalError("could not build a synthetic mouse event")
        }
        return event
    }

    private static func gestureChecks(_ check: (String, Bool) -> Void) {
        draggedSelectionChecks(check)
        clickChecks(check)
        passThroughChecks(check)
        cancelChecks(check)
    }

    private static func draggedSelectionChecks(_ check: (String, Bool) -> Void) {
        let rig = makeRig(text: "selected text")
        let start = center(column: 3, row: 0)
        rig.view.mouseDown(with: event(.leftMouseDown, at: start))
        check(
            "selection drag: a press on the selection is held, not forwarded",
            rig.selection.began.isEmpty && rig.sessions.items.isEmpty
        )
        rig.view.mouseDragged(with: event(.leftMouseDragged, at: CGPoint(x: start.x + 2, y: start.y)))
        check(
            "selection drag: movement under the threshold starts nothing",
            rig.sessions.items.isEmpty && rig.selection.began.isEmpty && rig.selection.extended.isEmpty
        )
        rig.view.mouseDragged(with: event(.leftMouseDragged, at: CGPoint(x: start.x + 30, y: start.y - 5)))
        check(
            "selection drag: movement past the threshold starts one session",
            rig.sessions.items.count == 1 && rig.view.isSelectionDragActive
        )
        check(
            "selection drag: the session carries the selected text",
            (rig.sessions.items.first?.item as? NSString) as String? == "selected text"
        )
        for step in 1...5 {
            rig.view.mouseDragged(
                with: event(.leftMouseDragged, at: CGPoint(x: start.x + 30 + CGFloat(step), y: start.y))
            )
        }
        rig.view.mouseUp(with: event(.leftMouseUp, at: CGPoint(x: start.x + 36, y: start.y)))
        check("selection drag: later drag events never start a second session", rig.sessions.items.count == 1)
        check(
            "selection drag: the pane's selection was never touched by the drag",
            rig.selection.began.isEmpty && rig.selection.extended.isEmpty && rig.selection.ended.isEmpty
        )
        check("selection drag: the program received no mouse report", rig.mouse.events.isEmpty)
    }

    private static func clickChecks(_ check: (String, Bool) -> Void) {
        // A click on the selection, with no travel, is an ordinary click.
        let click = makeRig()
        let spot = center(column: 3, row: 0)
        click.view.mouseDown(with: event(.leftMouseDown, at: spot))
        click.view.mouseUp(with: event(.leftMouseUp, at: spot))
        check(
            "selection drag: a click on the selection still begins a selection there",
            click.selection.began == [SelectionStart(cell: TerminalMouseCell(column: 3, row: 0), clickCount: 1)]
        )
        check(
            "selection drag: a click on the selection still ends it",
            click.selection.ended == [TerminalMouseCell(column: 3, row: 0)]
        )
        check("selection drag: a click starts no session", click.sessions.items.isEmpty)

        // Jitter under the threshold is still a click.
        let jitter = makeRig()
        jitter.view.mouseDown(with: event(.leftMouseDown, at: spot))
        jitter.view.mouseDragged(with: event(.leftMouseDragged, at: CGPoint(x: spot.x + 1, y: spot.y)))
        jitter.view.mouseUp(with: event(.leftMouseUp, at: CGPoint(x: spot.x + 1, y: spot.y)))
        check(
            "selection drag: jitter on the selection is a click, not a drag",
            jitter.sessions.items.isEmpty && jitter.selection.began.count == 1
        )

        // The held press is replayed once, in order, before the release.
        let order = makeRig()
        order.view.mouseDown(with: event(.leftMouseDown, at: spot))
        check("selection drag: nothing is begun before the button comes up", order.selection.began.isEmpty)
        order.view.mouseUp(with: event(.leftMouseUp, at: spot))
        check(
            "selection drag: the replayed press is begun once, then ended once",
            order.selection.began.count == 1 && order.selection.ended.count == 1
        )
    }

    private static func passThroughChecks(_ check: (String, Bool) -> Void) {
        // A press outside the selection selects exactly as before.
        let outside = makeRig()
        let away = center(column: 7, row: 2)
        outside.view.mouseDown(with: event(.leftMouseDown, at: away))
        check(
            "selection drag: a press outside the selection begins at once",
            outside.selection.began == [SelectionStart(cell: TerminalMouseCell(column: 7, row: 2), clickCount: 1)]
        )
        outside.view.mouseDragged(with: event(.leftMouseDragged, at: CGPoint(x: away.x + 40, y: away.y)))
        outside.view.mouseUp(with: event(.leftMouseUp, at: CGPoint(x: away.x + 40, y: away.y)))
        check(
            "selection drag: dragging from outside still selects",
            outside.selection.extended.count == 1 && outside.selection.ended.count == 1
                && outside.sessions.items.isEmpty
        )

        // Shift extends and Option makes a block: neither may become a drag.
        let spot = center(column: 3, row: 0)
        for (name, flags) in [("shift", NSEvent.ModifierFlags.shift), ("option", .option)] {
            let rig = makeRig()
            rig.view.mouseDown(with: event(.leftMouseDown, at: spot, modifiers: flags))
            check(
                "selection drag: \(name)-press on the selection begins at once",
                rig.selection.began.count == 1
            )
            rig.view.mouseDragged(with: event(.leftMouseDragged, at: CGPoint(x: spot.x + 40, y: spot.y), modifiers: flags))
            check(
                "selection drag: \(name)-drag on the selection starts no session",
                rig.sessions.items.isEmpty && rig.selection.extended.count == 1
            )
        }

        // A double click selects a word even over the selection.
        let double = makeRig()
        double.view.mouseDown(with: event(.leftMouseDown, at: spot, clickCount: 2))
        check(
            "selection drag: a double click on the selection begins a word selection at once",
            double.selection.began == [SelectionStart(cell: TerminalMouseCell(column: 3, row: 0), clickCount: 2)]
        )

        // A program that asked for mouse reports keeps its clicks.
        let reporting = makeRig()
        reporting.view.mouseTracking = .normal
        reporting.view.mouseDown(with: event(.leftMouseDown, at: spot))
        reporting.view.mouseDragged(with: event(.leftMouseDragged, at: CGPoint(x: spot.x + 40, y: spot.y)))
        check(
            "selection drag: with mouse reporting on, the program gets the press and no drag starts",
            reporting.sessions.items.isEmpty && reporting.mouse.events.first?.action == .press
        )

        // Without a source the view behaves as it did before this feature.
        let bare = makeRig()
        bare.view.selectionDragSource = nil
        bare.view.mouseDown(with: event(.leftMouseDown, at: spot))
        check(
            "selection drag: with no drag source a press begins at once",
            bare.selection.began.count == 1
        )

        // Text that vanished between press and drag falls back to selecting.
        let gone = makeRig(text: nil)
        gone.view.mouseDown(with: event(.leftMouseDown, at: spot))
        gone.view.mouseDragged(with: event(.leftMouseDragged, at: CGPoint(x: spot.x + 40, y: spot.y)))
        check(
            "selection drag: with nothing to drag, the held press becomes a normal selection drag",
            gone.sessions.items.isEmpty && gone.selection.began.count == 1
                && gone.selection.extended.count == 1
        )
    }

    private static func cancelChecks(_ check: (String, Bool) -> Void) {
        let rig = makeRig()
        let start = center(column: 3, row: 0)
        rig.view.mouseDown(with: event(.leftMouseDown, at: start))
        rig.view.mouseDragged(with: event(.leftMouseDragged, at: CGPoint(x: start.x + 40, y: start.y)))
        check("selection drag: a session is active before it ends", rig.view.isSelectionDragActive)

        let clipboard = NSPasteboard.general.changeCount
        rig.view.finishSelectionDrag(operation: [])
        check("selection drag: a cancelled drag clears the session", !rig.view.isSelectionDragActive)
        check(
            "selection drag: a cancelled drag changes no selection",
            rig.selection.began.isEmpty && rig.selection.extended.isEmpty && rig.selection.ended.isEmpty
        )
        check("selection drag: a cancelled drag sends nothing to the program", rig.mouse.events.isEmpty)
        check(
            "selection drag: a cancelled drag leaves the clipboard alone",
            NSPasteboard.general.changeCount == clipboard
        )

        // The next gesture works from a clean state.
        rig.view.mouseDown(with: event(.leftMouseDown, at: start))
        rig.view.mouseDragged(with: event(.leftMouseDragged, at: CGPoint(x: start.x + 40, y: start.y)))
        check("selection drag: a later gesture starts a fresh session", rig.sessions.items.count == 2)
    }
}

// MARK: - Test doubles

@MainActor
private final class SessionLog {
    var items: [NSDraggingItem] = []
}

@MainActor
private final class StubDragSource: TerminalSelectionDragSource {
    let text: String?

    init(text: String?) {
        self.text = text
    }

    func selectionContains(cell: TerminalMouseCell) -> Bool {
        cell.row == 0 && (2..<6).contains(cell.column)
    }

    func selectionDragItem(at point: NSPoint) -> NSDraggingItem? {
        guard let text else { return nil }
        return SelectionDrag.draggingItem(for: text, at: point)
    }
}

private struct SelectionStart: Equatable {
    var cell: TerminalMouseCell
    var clickCount: Int
}

@MainActor
private final class RecordingMouseSink: TerminalMouseSink {
    var events: [TerminalMouseEvent] = []

    func sendMouse(_ event: TerminalMouseEvent) {
        events.append(event)
    }
}

@MainActor
private final class RecordingSelectionSink: TerminalMouseSelectionSink {
    var began: [SelectionStart] = []
    var extended: [TerminalMouseCell] = []
    var ended: [TerminalMouseCell] = []

    func beginSelection(at cell: TerminalMouseCell, clickCount: Int) {
        began.append(SelectionStart(cell: cell, clickCount: clickCount))
    }

    func extendSelection(to cell: TerminalMouseCell) {
        extended.append(cell)
    }

    func endSelection(at cell: TerminalMouseCell) {
        ended.append(cell)
    }
}
