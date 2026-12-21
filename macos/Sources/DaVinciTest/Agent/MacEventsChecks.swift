import AppKit
import Carbon
import CoreGraphics
@testable import DaVinciKit
import Foundation

private let fakeLayout = MacKeyboardLayout(
    unmodified: [
        "a": .init(keyCode: 0, needsShift: false),
        "s": .init(keyCode: 1, needsShift: false),
        "1": .init(keyCode: 18, needsShift: false),
        "q": .init(keyCode: 12, needsShift: false),
    ],
    shifted: [
        "a": .init(keyCode: 0, needsShift: true),
        "!": .init(keyCode: 18, needsShift: true),
        "q": .init(keyCode: 12, needsShift: true),
    ]
)

/// P21.3: background and Drive event posting, layout-aware chords, held
/// state, the marker and the stop switch.
@MainActor
enum MacEventsChecks {
    static func run(_ check: (String, Bool) -> Void) {
        chunkerChecks(check)
        chordChecks(check)
        textChecks(check)
        chordPostingChecks(check)
        driveChecks(check)
        heldStateChecks(check)
        markerChecks(check)
        stopDetectorChecks(check)
        stopTimingChecks(check)
    }

    // MARK: - Fixtures

    private final class RecordingSink: MacEventSink, @unchecked Sendable {
        struct Posted {
            let event: CGEvent
            let pid: pid_t?
        }

        private let lock = NSLock()
        private var items: [Posted] = []

        func post(_ event: CGEvent, to pid: pid_t?) {
            lock.lock()
            items.append(Posted(event: event, pid: pid))
            lock.unlock()
        }

        var posted: [Posted] {
            lock.lock()
            defer { lock.unlock() }
            return items
        }

        func clear() {
            lock.lock()
            items.removeAll()
            lock.unlock()
        }
    }

    private static func unicodeString(of event: CGEvent) -> String {
        var chars = [UniChar](repeating: 0, count: 64)
        var actual = 0
        chars.withUnsafeMutableBufferPointer { buffer in
            event.keyboardGetUnicodeString(
                maxStringLength: 64,
                actualStringLength: &actual,
                unicodeString: buffer.baseAddress
            )
        }
        guard actual > 0 else { return "" }
        return String(utf16CodeUnits: chars, count: actual)
    }

    // MARK: - Chunker

    private static func chunkerChecks(_ check: (String, Bool) -> Void) {
        let long = String(repeating: "a", count: 45)
        let chunks = MacUnicodeChunker.chunks(long)
        check(
            "events: unicode text is cut into chunks of at most 20 UTF-16 units",
            chunks.map(\.count) == [20, 20, 5] && chunks.allSatisfy { $0.count <= 20 }
        )
        let withEmoji = String(repeating: "x", count: 19) + "😀" + "tail"
        let emojiChunks = MacUnicodeChunker.chunks(withEmoji)
        let rebuilt = emojiChunks.flatMap { $0 }
        check(
            "events: a chunk boundary never splits a surrogate pair",
            rebuilt == Array(withEmoji.utf16)
                && emojiChunks.allSatisfy { chunk in
                    chunk.count <= 20 && chunk.first.map { $0 < 0xDC00 || $0 > 0xDFFF } == true
                }
                && emojiChunks.map(\.count) == [19, 6]
        )
    }

    // MARK: - Chord parsing and layout

    private static func chordChecks(_ check: (String, Bool) -> Void) {
        let parsed = MacKeyChord.parse("cmd+shift+s")
        check(
            "events: chord parse reads modifiers and key",
            parsed == MacKeyChord(key: "s", modifiers: [.command, .shift])
        )
        check(
            "events: symbols and aliases parse",
            MacKeyChord.parse("⌘Q") == MacKeyChord(key: "q", modifiers: [.command, .shift])
                && MacKeyChord.parse("ctrl+option+space") == MacKeyChord(key: "space", modifiers: [.control, .option])
                && MacKeyChord.parse("cmd+plus") == MacKeyChord(key: "+", modifiers: [.command])
                && MacKeyChord.parse("") == nil
                && MacKeyChord.parse("hyper+a") == nil
        )

        let stroke = MacChordResolver.resolve(MacKeyChord(key: "s", modifiers: [.command]), layout: fakeLayout)
        check(
            "events: a letter resolves through the layout, not a US table",
            stroke == MacKeyStroke(keyCode: 1, flags: [.maskCommand])
        )
        let shifted = MacChordResolver.resolve(MacKeyChord(key: "!", modifiers: [.command]), layout: fakeLayout)
        check(
            "events: a shifted symbol adds Shift to the layout key code",
            shifted == MacKeyStroke(keyCode: 18, flags: [.maskCommand, .maskShift])
        )
        let escape = MacChordResolver.resolve("escape", layout: nil)
        check(
            "events: hardware-position keys resolve without a layout",
            escape?.keyCode == CGKeyCode(kVK_Escape)
                && MacChordResolver.resolve("return", layout: nil)?.keyCode == CGKeyCode(kVK_Return)
                && MacChordResolver.resolve("a", layout: nil) == nil
        )

        guard let live = MacKeyboardLayout.current(),
              let sample = live.unmodified.keys.sorted().first(where: { $0.count == 1 }) else {
            check("events: the current keyboard layout loads through UCKeyTranslate", false)
            return
        }
        let liveStroke = MacChordResolver.resolve(MacKeyChord(key: sample), layout: live)
        check(
            "events: the current keyboard layout loads through UCKeyTranslate and round-trips",
            liveStroke?.keyCode == live.unmodified[sample]?.keyCode
        )
        let missing = MacChordResolver.resolve(MacKeyChord(key: "\u{2603}"), layout: fakeLayout)
        check(
            "events: a key the layout does not produce is refused",
            missing == nil
        )
    }

    // MARK: - Text

    private static func textChecks(_ check: (String, Bool) -> Void) {
        let sink = RecordingSink()
        let poster = MacEventPoster(sink: sink, layout: { fakeLayout })
        let text = String(repeating: "a", count: 25)
        let ok = poster.typeText(text, mode: .background, pid: 42)
        let posted = sink.posted
        let chunks = posted.map { unicodeString(of: $0.event) }
        let uniqueChunks = stride(from: 0, to: posted.count, by: 2).map { unicodeString(of: posted[$0].event) }
        check(
            "events: background text is posted to the target pid in 20-unit chunks",
            ok && posted.count == 4
                && uniqueChunks.map(\.utf16.count) == [20, 5]
                && uniqueChunks.joined() == text
                && posted.allSatisfy { $0.pid == 42 }
                && posted.allSatisfy { MacEventMarker.isOurs($0.event) }
        )
        check(
            "events: every text event pairs a key-down with a key-up",
            stride(from: 0, to: posted.count, by: 2).allSatisfy { index in
                posted[index].event.type == .keyDown
                    && posted[index + 1].event.type == .keyUp
                    && unicodeString(of: posted[index].event) == unicodeString(of: posted[index + 1].event)
            }
                && chunks.count == posted.count
        )
        let driveSink = RecordingSink()
        let drivePoster = MacEventPoster(sink: driveSink, layout: { fakeLayout })
        _ = drivePoster.typeText("hi", mode: .drive, pid: 42)
        check(
            "events: Drive text goes to the HID tap, not the pid",
            driveSink.posted.count == 2 && driveSink.posted.allSatisfy { $0.pid == nil }
        )
    }

    // MARK: - Chords posted

    private static func chordPostingChecks(_ check: (String, Bool) -> Void) {
        let sink = RecordingSink()
        let poster = MacEventPoster(sink: sink, layout: { fakeLayout })
        let ok = poster.postChord("cmd+shift+s", mode: .background, pid: 42)
        let posted = sink.posted
        check(
            "events: a background chord posts a key-down and key-up to the pid with layout key code and flags",
            ok && posted.count == 2
                && posted.allSatisfy { $0.pid == 42 }
                && posted.allSatisfy { $0.event.getIntegerValueField(.keyboardEventKeycode) == 1 }
                && posted.allSatisfy { $0.event.flags.contains([.maskCommand, .maskShift]) }
                && posted[0].event.type == .keyDown && posted[1].event.type == .keyUp
                && posted.allSatisfy { MacEventMarker.isOurs($0.event) }
        )
        sink.clear()
        let bad = poster.postChord("cmd+\u{2603}", mode: .background, pid: 42)
        check(
            "events: an unresolvable chord posts nothing and returns false",
            !bad && sink.posted.isEmpty
        )
        sink.clear()
        let noTarget = poster.postChord("cmd+q", mode: .background, pid: nil)
        check(
            "events: a background chord without a target is refused",
            !noTarget && sink.posted.isEmpty
        )
        let driveSink = RecordingSink()
        let drivePoster = MacEventPoster(sink: driveSink, layout: { fakeLayout })
        let driveOK = drivePoster.postChord("cmd+q", mode: .drive, pid: 42)
        check(
            "events: a Drive chord posts at the HID tap with the layout key code",
            driveOK && driveSink.posted.count == 2
                && driveSink.posted.allSatisfy { $0.pid == nil }
                && driveSink.posted.allSatisfy { $0.event.getIntegerValueField(.keyboardEventKeycode) == 12 }
                && driveSink.posted.allSatisfy { $0.event.flags.contains(.maskCommand) }
        )
    }

    // MARK: - Pointer

    private static func driveChecks(_ check: (String, Bool) -> Void) {
        let sink = RecordingSink()
        let poster = MacEventPoster(sink: sink, layout: { fakeLayout })
        let point = CGPoint(x: 120, y: 240)

        _ = poster.move(to: point, mode: .drive, pid: nil)
        let moved = sink.posted
        check(
            "events: Drive move posts a marked mouseMoved at the point",
            moved.count == 1 && moved.first?.event.type == .mouseMoved
                && moved.first?.event.location == point
                && moved.first?.pid == nil
                && moved.allSatisfy { MacEventMarker.isOurs($0.event) }
        )

        sink.clear()
        _ = poster.click(at: point, mode: .background, pid: 9)
        let backgroundClick = sink.posted
        check(
            "events: a background click posts down and up to the pid with a marker",
            backgroundClick.count == 2
                && backgroundClick[0].event.type == .leftMouseDown
                && backgroundClick[1].event.type == .leftMouseUp
                && backgroundClick.allSatisfy { $0.pid == 9 }
                && backgroundClick.allSatisfy { $0.event.location == point }
                && backgroundClick.allSatisfy { MacEventMarker.isOurs($0.event) }
        )

        sink.clear()
        _ = poster.click(at: point, count: 2, mode: .drive, pid: nil)
        let doubleClick = sink.posted
        check(
            "events: a Drive double click moves and posts two clicks with click state 1 then 2",
            doubleClick.map(\.event.type) == [.mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDown, .leftMouseUp]
                && doubleClick[1].event.getIntegerValueField(.mouseEventClickState) == 1
                && doubleClick[3].event.getIntegerValueField(.mouseEventClickState) == 2
                && doubleClick.allSatisfy { $0.pid == nil && MacEventMarker.isOurs($0.event) }
        )

        sink.clear()
        _ = poster.click(at: point, button: .right, mode: .drive, pid: nil)
        let rightClick = sink.posted
        check(
            "events: a right click posts rightMouseDown and rightMouseUp",
            rightClick.map(\.event.type) == [.mouseMoved, .rightMouseDown, .rightMouseUp]
        )

        sink.clear()
        let end = CGPoint(x: 220, y: 300)
        _ = poster.drag(from: point, to: end, steps: 4, mode: .drive, pid: nil)
        let drag = sink.posted
        check(
            "events: a drag posts move, down, dragged steps and up ending at the target",
            drag.map(\.event.type) == [.mouseMoved, .leftMouseDown, .leftMouseDragged, .leftMouseDragged, .leftMouseDragged, .leftMouseDragged, .leftMouseUp]
                && drag.last?.event.location == end
                && drag.allSatisfy { $0.pid == nil && MacEventMarker.isOurs($0.event) }
        )

        sink.clear()
        _ = poster.drag(from: point, to: end, steps: 2, mode: .background, pid: 5)
        let backgroundDrag = sink.posted
        check(
            "events: a background drag posts to the pid",
            backgroundDrag.count == 5 && backgroundDrag.allSatisfy { $0.pid == 5 }
                && backgroundDrag.contains { $0.event.type == .leftMouseDragged }
        )

        sink.clear()
        _ = poster.scroll(deltaX: 0, deltaY: -40, at: point, mode: .drive, pid: nil)
        let scroll = sink.posted
        check(
            "events: scroll posts a marked scroll event at the point",
            scroll.count == 1 && scroll.first?.event.type == .scrollWheel
                && scroll.first?.event.location == point
                && scroll.allSatisfy { MacEventMarker.isOurs($0.event) }
        )
    }

    // MARK: - Held state

    private static func heldStateChecks(_ check: (String, Bool) -> Void) {
        let sink = RecordingSink()
        let poster = MacEventPoster(sink: sink, layout: { fakeLayout })

        _ = poster.holdMouse(at: CGPoint(x: 10, y: 20), mode: .drive, pid: nil)
        check(
            "events: hold mouse posts the button down and remembers it",
            sink.posted.count == 1 && sink.posted.first?.event.type == .leftMouseDown
                && poster.heldMouseCount == 1
        )
        sink.clear()
        poster.releaseAll()
        check(
            "events: releaseAll lifts a held mouse button",
            poster.heldMouseCount == 0
                && sink.posted.count == 1
                && sink.posted.first?.event.type == .leftMouseUp
                && sink.posted.allSatisfy { $0.pid == nil && MacEventMarker.isOurs($0.event) }
        )

        sink.clear()
        _ = poster.holdMouse(at: CGPoint(x: 10, y: 20), button: .right, mode: .background, pid: 7)
        _ = poster.holdMouse(at: CGPoint(x: 30, y: 40), button: .left, mode: .background, pid: 7)
        sink.clear()
        let released = poster.releaseMouse(at: CGPoint(x: 35, y: 45), button: .left, mode: .background, pid: 7)
        check(
            "events: release mouse posts the up event to the held destination",
            released && poster.heldMouseCount == 1
                && sink.posted.count == 1
                && sink.posted.first?.event.type == .leftMouseUp
                && sink.posted.first?.event.location == CGPoint(x: 35, y: 45)
                && sink.posted.first?.pid == 7
        )
        sink.clear()
        poster.releaseAll()
        check(
            "events: releaseAll lifts every remaining button without leaving state",
            poster.heldMouseCount == 0 && poster.heldKeyCount == 0
                && sink.posted.count == 1 && sink.posted.first?.event.type == .rightMouseUp
        )

        sink.clear()
        let chord = MacKeyChord(key: "a", modifiers: .command)
        _ = poster.keyDown(chord, mode: .drive, pid: nil)
        _ = poster.keyDown(MacKeyChord(key: "s"), mode: .background, pid: 8)
        check(
            "events: held keys are remembered per destination",
            poster.heldKeyCount == 2
                && sink.posted.map(\.event.type) == [.keyDown, .keyDown]
        )
        sink.clear()
        poster.releaseAll()
        let ups = sink.posted
        check(
            "events: releaseAll lifts held keys in the mode that held them",
            poster.heldKeyCount == 0 && ups.count == 2
                && ups.allSatisfy { $0.event.type == .keyUp && MacEventMarker.isOurs($0.event) }
                && ups.contains { $0.pid == nil && $0.event.flags.contains(.maskCommand) }
                && ups.contains { $0.pid == 8 }
        )
    }

    // MARK: - Marker

    private static func markerChecks(_ check: (String, Bool) -> Void) {
        guard let fresh = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true) else {
            check("events: a fresh event is not ours", false)
            return
        }
        let before = MacEventMarker.isOurs(fresh)
        MacEventMarker.apply(to: fresh)
        check(
            "events: the marker is set in eventSourceUserData and recognised",
            !before && MacEventMarker.isOurs(fresh)
                && fresh.getIntegerValueField(.eventSourceUserData) == MacEventMarker.value
        )
    }

    // MARK: - Stop detector

    private static func stopDetectorChecks(_ check: (String, Bool) -> Void) {
        var detector = MacStopDetector()
        check(
            "stop: one Esc does not trip; Esc twice within 1 s trips",
            detector.handle(.keyDown(53), isOurs: false, time: 10) == nil
                && detector.handle(.keyDown(53), isOurs: false, time: 10.5) == .escapeTwice
        )
        var slow = MacStopDetector()
        check(
            "stop: two Esc presses more than 1 s apart do not trip",
            slow.handle(.keyDown(53), isOurs: false, time: 0) == nil
                && slow.handle(.keyDown(53), isOurs: false, time: 1.01) == nil
        )
        var marked = MacStopDetector(driveActive: true)
        check(
            "stop: our marked events never trip, even in Drive",
            marked.handle(.keyDown(0), isOurs: true, time: 0) == nil
                && marked.handle(.mouseMoved, isOurs: true, time: 1) == nil
                && marked.handle(.keyDown(53), isOurs: true, time: 2) == nil
                && marked.handle(.keyDown(53), isOurs: true, time: 2.1) == nil
        )
        var background = MacStopDetector()
        check(
            "stop: a person's key or mouse in Background does not trip the switch",
            background.handle(.keyDown(1), isOurs: false, time: 0) == nil
                && background.handle(.mouseMoved, isOurs: false, time: 1) == nil
                && background.handle(.mouseDown, isOurs: false, time: 2) == nil
        )
        var drive = MacStopDetector(driveActive: true)
        check(
            "stop: in Drive one unmarked key trips at once",
            drive.handle(.keyDown(1), isOurs: false, time: 0) == .personTookOver
        )
        var driveMouse = MacStopDetector(driveActive: true)
        check(
            "stop: in Drive one unmarked mouse move trips at once",
            driveMouse.handle(.mouseMoved, isOurs: false, time: 0) == .personTookOver
        )
        var driveClick = MacStopDetector(driveActive: true)
        check(
            "stop: in Drive an unmarked click or scroll trips at once",
            driveClick.handle(.mouseDown, isOurs: false, time: 0) == .personTookOver
                && driveClick.handle(.scroll, isOurs: false, time: 0.1) == .personTookOver
        )
    }

    // MARK: - Stop timing

    private static func stopTimingChecks(_ check: (String, Bool) -> Void) {
        let center = MacStopCenter.shared
        let tripsBefore = center.tripCount
        let released = DispatchSemaphore(value: 0)
        let releaserID = center.addReleaser { released.signal() }
        let stepFinished = DispatchSemaphore(value: 0)
        let handlerID = center.addHandler { _ in
            // Simulate cancelling a running step: the continuation resumes on
            // another thread, as a task's cancellation would.
            DispatchQueue.global().async { stepFinished.signal() }
        }

        var detector = MacStopDetector()
        _ = detector.handle(.keyDown(53), isOurs: false, time: 0)
        let start = ProcessInfo.processInfo.systemUptime
        let reason = detector.handle(.keyDown(53), isOurs: false, time: 0.2)
        let tripped = reason.map { center.trip($0) } ?? false
        let releasedInTime = released.wait(timeout: .now() + 0.1) == .success
        let stoppedInTime = stepFinished.wait(timeout: .now() + 0.1) == .success
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        center.removeHandler(handlerID)
        center.removeReleaser(releaserID)

        print(String(format: "stop: Esc twice stopped a running step in %.2f ms", elapsed * 1000))
        check(
            "stop: Esc twice stops a running step and releases everything within 100 ms",
            tripped && releasedInTime && stoppedInTime && elapsed < 0.1
                && center.tripCount == tripsBefore + 1
                && center.lastReason == .escapeTwice
        )

        let watcher = MacStopWatcher()
        watcher.setDriveActive(true)
        let driveOn = watcher.isDriveActive
        watcher.setDriveActive(false)
        check(
            "stop: the watcher's Drive state toggles",
            driveOn && !watcher.isDriveActive
        )

        let switchFired = DispatchSemaphore(value: 0)
        let token = StopSwitch.shared.addHandler { switchFired.signal() }
        StopSwitch.shared.trip()
        StopSwitch.shared.removeHandler(token)
        check(
            "stop: StopSwitch.trip reaches registered handlers",
            switchFired.wait(timeout: .now() + 1) == .success
        )
    }
}
