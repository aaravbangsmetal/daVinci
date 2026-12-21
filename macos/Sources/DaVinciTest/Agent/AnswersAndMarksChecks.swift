import AppKit
@testable import DaVinciKit
import CoreGraphics
import Foundation

@MainActor
enum AnswersAndMarksChecks {
    static func run(_ check: (String, Bool) -> Void) {
        roundTrip(check)
        cardRules(check)
        cardControlsAndInsert(check)
        confirmationRules(check)
        markRules(check)
        registryAndColors(check)
        if let directory = ProcessInfo.processInfo.environment["DAVINCI_ASK_SHOTS"], !directory.isEmpty {
            captureShots(in: URL(fileURLWithPath: directory, isDirectory: true))
        }
    }

    // MARK: Fixtures

    private static func fixtureElements() -> [Element] {
        [
            Element(
                index: 1,
                role: "AXButton",
                name: "Send",
                frame: CGRect(x: 200, y: 200, width: 120, height: 40),
                actions: ["AXPress"]
            ),
            Element(
                index: 2,
                role: "AXTextField",
                name: "Name",
                frame: CGRect(x: 200, y: 300, width: 220, height: 28),
                actions: ["AXPress"]
            ),
        ]
    }

    private static func makeController(
        settings: AskDisplaySettings = AskDisplaySettings(),
        windowFrame: CGRect? = CGRect(x: 100, y: 100, width: 800, height: 600)
    ) -> (AnswersAndMarksController, CompanionOverlay) {
        let companion = CompanionOverlay(settings: settings, markFade: 0.05)
        companion.reduceMotionProvider = { true }
        let controller = AnswersAndMarksController(settings: settings, companion: companion)
        controller.elements = fixtureElements()
        if let windowFrame {
            controller.windowFrameProvider = { windowFrame }
        }
        return (controller, companion)
    }

    // MARK: Round trip

    private static func roundTrip(_ check: (String, Bool) -> Void) {
        let (controller, companion) = makeController()
        defer {
            controller.clear()
            companion.panel.orderOut(nil)
        }
        let frame = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let indices: Set<Int> = [1, 2]

        let lines: [String] = [
            "say \"Here we go\"",
            "answer \"An answer\"",
            "answer #1 \"Beside the button\"",
            "answer pane p1 \"Beside the pane\"",
            "answer 250 240 \"At a point\"",
            "box #1 \"Field\"",
            "box 250 240 120 60 \"Area\"",
            "arrow 250 240 380 300 \"Flow\"",
            "arrow 250 240 #1 \"To the button\"",
            "step 1 #1 \"Click it\"",
            "step 2 300 320 \"Type here\"",
            "note 320 340 \"Remember this\"",
            "note #1 \"About the button\"",
            "highlight #1 120 40",
            "highlight 250 240 120 60",
            "point #1 \"Look here\"",
            "point 320 340 \"This point\"",
            "circle #1 40",
            "circle 320 340 36",
        ]
        var failures: [String] = []
        for line in lines {
            guard let step = StepParser.parse(line, frame: frame, elementIndices: indices) else {
                failures.append("parse failed: \(line)")
                continue
            }
            let id = controller.show(step, anchor: .pointer)
            if id.isEmpty { failures.append("no id: \(line)") }
            if step == .clear { continue }
            if !(controller.list().contains { $0.id == id }) && !(sayID(step, id)) {
                // `say` is a transient bubble, not a persistent surface.
                if case .say = step {} else { failures.append("not listed: \(line) -> \(id)") }
            }
            if case .say = step {
                if !companion.isBubbleVisible { failures.append("say bubble not shown: \(line)") }
                controller.erase(id)
            }
            if case .answer = step {
                if let panel = controller.window(forID: id) {
                    if panel.sharingType != .none { failures.append("card capture: \(line)") }
                } else {
                    failures.append("answer card missing: \(line)")
                }
                controller.erase(id)
            }
        }
        check("answers and marks: every show verb round-trips through AskSurfaces", failures.isEmpty)
        for failure in failures.prefix(8) { print("  \(failure)") }

        // The list carries the anchor and kind of each live surface.
        let boxStep = StepParser.parse("box #1 \"Field\"", frame: frame, elementIndices: indices)
        let boxID = boxStep.map { controller.show($0, anchor: .pointer) } ?? ""
        guard let boxInfo = controller.list().first(where: { $0.id == boxID }) else {
            check("answers and marks: marks list with kind, anchor and frame", false)
            return
        }
        check(
            "answers and marks: marks list with kind, anchor and frame",
            boxInfo.kind == .mark && boxInfo.anchor == .element(1)
                && boxInfo.frame == CGRect(x: 200, y: 200, width: 120, height: 40)
        )

        // edit, move, pin, erase and clear round-trip through `show`.
        controller.show(
            .edit(id: boxID, change: SurfaceChange(size: "large", color: "red", anchor: .point(CGPoint(x: 340, y: 260)))),
            anchor: .pointer
        )
        let edited = controller.list().first { $0.id == boxID }
        let editedMark = companion.mark(forID: boxID)
        check(
            "answers and marks: edit moves and recolours a mark",
            edited?.anchor == .point(CGPoint(x: 340, y: 260))
                && edited?.frame.origin == CGPoint(x: 340, y: 260)
                && editedMark?.colorName == "red"
        )
        controller.show(.move(id: boxID, anchor: .point(CGPoint(x: 360, y: 280))), anchor: .pointer)
        check(
            "answers and marks: move re-anchors a mark",
            controller.list().first { $0.id == boxID }?.frame.origin == CGPoint(x: 360, y: 280)
        )
        controller.show(.pin(id: boxID), anchor: .pointer)
        check(
            "answers and marks: pin keeps a mark",
            companion.isMarkPinned(boxID)
        )
        controller.show(.erase(id: boxID), anchor: .pointer)
        check(
            "answers and marks: erase removes a mark",
            !controller.list().contains { $0.id == boxID } && companion.mark(forID: boxID) == nil
        )

        // Edit and move on an answer card keep it on screen and update its
        // anchor and size.
        let cardStep = StepParser.parse("answer \"A card\"", frame: frame, elementIndices: indices)!
        let cardID = controller.show(cardStep, anchor: .point(CGPoint(x: 300, y: 280)))
        let before = controller.list().first { $0.id == cardID }
        let beforeFont = fontPointSize(of: controller.window(forID: cardID))
        controller.show(
            .edit(id: cardID, change: SurfaceChange(size: "xlarge", color: "red", anchor: .point(CGPoint(x: 320, y: 300)))),
            anchor: .pointer
        )
        let after = controller.list().first { $0.id == cardID }
        let afterFont = fontPointSize(of: controller.window(forID: cardID))
        check(
            "answers and marks: edit updates an answer card's size and anchor",
            before != nil && after != nil && after?.anchor == .point(CGPoint(x: 320, y: 300))
                && beforeFont > 0 && afterFont > beforeFont
        )
        controller.show(.clear, anchor: .pointer)
        check("answers and marks: clear removes cards and marks", controller.list().isEmpty)

        // `newest` and `surfaceUnderPointer` follow live surfaces.
        let pointer = NSEvent.mouseLocation
        let pointStep = Step.point(target: .point(pointer), label: "Here")
        let pointID = controller.show(pointStep, anchor: .pointer)
        let firstID = controller.newest() ?? ""
        let under = controller.surfaceUnderPointer() ?? ""
        controller.erase(pointID)
        let newestAfter = controller.newest()
        check(
            "answers and marks: newest and surfaceUnderPointer find live surfaces",
            firstID == pointID && under == pointID && newestAfter == nil
        )
    }

    private static func sayID(_ step: Step, _ id: String) -> Bool {
        if case .say = step { return !id.isEmpty }
        return false
    }

    // MARK: Answer card rules

    private static func cardRules(_ check: (String, Bool) -> Void) {
        let (controller, companion) = makeController()
        defer {
            controller.clear()
            companion.panel.orderOut(nil)
        }
        let markdown = "# Heading\n\nSome **bold** text and `code`.\n\n- one\n- two"
        let id = controller.show(.answer(text: markdown, anchor: .pointer), anchor: .pointer)
        guard let panel = controller.window(forID: id) else {
            check("answers and marks: answer card panel exists", false)
            return
        }
        check(
            "answers and marks: card is a non-activating borderless panel",
            panel.styleMask.contains(.borderless) && panel.styleMask.contains(.nonactivatingPanel)
                && !panel.styleMask.contains(.titled) && !panel.isOpaque
        )
        check(
            "answers and marks: card is absent from capture",
            panel.sharingType == .none && companion.panel.sharingType == .none
        )
        check(
            "answers and marks: card receives clicks for its controls",
            !panel.ignoresMouseEvents && panel.canBecomeKey && !panel.canBecomeMain
        )
        let textView = firstTextView(in: panel.contentView)
        let buttons = allButtons(in: panel.contentView)
        let titles = buttons.map(\.title)
        let attributed = textView?.textStorage
        let headingFont = attributed?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        let bodyIndex = (textView?.string as NSString?)?.range(of: "Some").location ?? 0
        let bodyFont = attributed?.attribute(.font, at: min(bodyIndex, max(0, (attributed?.length ?? 1) - 1)), effectiveRange: nil) as? NSFont
        check(
            "answers and marks: card renders Markdown in a read-only scrolling text view",
            textView != nil && textView?.isEditable == false && textView?.isSelectable == true
                && textView?.enclosingScrollView != nil
                && (textView?.string.contains("Heading") ?? false)
                && (textView?.string.contains("one") ?? false)
                && (headingFont?.pointSize ?? 0) > (bodyFont?.pointSize ?? 0)
        )
        check(
            "answers and marks: card has Copy, Insert and Close buttons",
            titles.contains("Copy") && titles.contains("Insert") && titles.contains("Close")
        )

        // Card stays until closed, and Esc on the card closes it.
        pump(0.3)
        let stays = controller.list().contains { $0.id == id }
        panel.cancelOperation(nil)
        let closedByEscape = !controller.list().contains { $0.id == id }
        let secondID = controller.show(.answer(text: "Second", anchor: .pointer), anchor: .pointer)
        controller.erase(secondID)
        check(
            "answers and marks: card stays until Esc, Close or erase",
            stays && closedByEscape && !controller.list().contains { $0.id == secondID }
        )

        // It stays on the anchor's screen and inside its visible frame.
        if let screen = NSScreen.main ?? NSScreen.screens.first {
            let visible = screen.visibleFrame
            let anchor = CGPoint(x: visible.maxX - 8, y: visible.midY)
            let edgeID = controller.show(.answer(text: "Near the edge", anchor: .point(anchor)), anchor: .pointer)
            if let edgePanel = controller.window(forID: edgeID) {
                let frame = edgePanel.frame
                check(
                    "answers and marks: card stays beside its anchor on the anchor's screen",
                    frame.minX >= visible.minX && frame.maxX <= visible.maxX
                        && frame.minY >= visible.minY && frame.maxY <= visible.maxY
                        && !frame.contains(CGPoint(x: anchor.x - 2, y: anchor.y))
                )
            } else {
                check("answers and marks: card stays beside its anchor on the anchor's screen", false)
            }
            controller.erase(edgeID)
        } else {
            print("SKIP answers and marks: no screen for card anchor placement")
        }

        // ask.answer.textSize and edit size= scale the text live.
        let sizeID = controller.show(.answer(text: "Body text", anchor: .pointer), anchor: .pointer)
        let regularSize = fontPointSize(of: controller.window(forID: sizeID))
        controller.settings = AskDisplaySettings(answerTextSize: "xlarge")
        let largeSize = fontPointSize(of: controller.window(forID: sizeID))
        controller.edit(sizeID, SurfaceChange(size: "small"))
        let smallSize = fontPointSize(of: controller.window(forID: sizeID))
        controller.settings = AskDisplaySettings(answerTextSize: "large")
        let stillSmall = fontPointSize(of: controller.window(forID: sizeID))
        check(
            "answers and marks: ask.answer.textSize and edit size scale the card text",
            largeSize > regularSize && smallSize < regularSize && abs(stillSmall - smallSize) < 0.01
        )
        controller.erase(sizeID)

        // A card never appears in the companion overlay.
        let markID = controller.show(.point(target: .element(1), label: "Point"), anchor: .pointer)
        check(
            "answers and marks: cards live only in their own panels, not in the overlay",
            companion.markIDs().contains(markID) && !companion.markIDs().contains(id)
        )
    }

    private static func cardControlsAndInsert(_ check: (String, Bool) -> Void) {
        let (controller, companion) = makeController()
        defer {
            controller.clear()
            companion.panel.orderOut(nil)
        }
        var inserted: [String] = []
        controller.insertHandler = { text in
            inserted.append(text)
            return true
        }
        let id = controller.show(.answer(text: "Insert me", anchor: .pointer), anchor: .pointer)
        var clickedInsert = false
        if let panel = controller.window(forID: id) {
            let buttons = allButtons(in: panel.contentView)
            if let insert = buttons.first(where: { $0.title == "Insert" }) {
                insert.performClick(nil)
                clickedInsert = !inserted.isEmpty
            }
            if let close = buttons.first(where: { $0.title == "Close" }) {
                close.performClick(nil)
            }
        }
        check(
            "answers and marks: Insert and Close buttons work",
            clickedInsert && inserted == ["Insert me"]
                && !controller.list().contains { $0.id == id }
        )

        // The gate still runs: destructive shell text is refused, while a
        // multi-line answer is confirmed by the person's Insert click.
        controller.insertContext = GateContext(
            personRequest: nil,
            driveEnabled: false,
            elements: [],
            paneProgram: "zsh",
            paneAtPrompt: true
        )
        inserted.removeAll()
        let denied = controller.insert("sudo rm -rf /")
        let allowed = controller.insert("mv a b")
        let newline = controller.insert("line one\nline two")
        check(
            "answers and marks: Insert goes through the gate",
            !denied && allowed && newline
                && inserted == ["mv a b", "line one\nline two"]
        )
    }

    // MARK: Confirmation card

    private static func confirmationRules(_ check: (String, Bool) -> Void) {
        let (controller, companion) = makeController()
        defer {
            controller.clear()
            companion.panel.orderOut(nil)
        }
        var allowed = 0
        var denied = 0
        let id = controller.showConfirmation(
            question: "Send this message?",
            anchor: .point(CGPoint(x: 300, y: 300)),
            onAllow: { allowed += 1 },
            onDeny: { denied += 1 }
        )
        guard let panel = controller.window(forID: id) else {
            check("answers and marks: confirmation card panel exists", false)
            return
        }
        let buttons = allButtons(in: panel.contentView)
        let titles = buttons.map(\.title)
        check(
            "answers and marks: confirmation card has question, Deny and Allow",
            controller.question(forID: id) == "Send this message?"
                && titles.contains("Deny") && titles.contains("Allow")
                && panel.styleMask.contains(.nonactivatingPanel)
                && panel.sharingType == .none
        )
        let frameBefore = panel.frame
        controller.edit(id, SurfaceChange(size: "small", color: "red", anchor: .pointer))
        controller.move(id, .pointer)
        controller.pin(id)
        controller.erase(id)
        controller.clear()
        let stillThere = controller.list().contains { $0.id == id }
        let frameSame = controller.window(forID: id)?.frame == frameBefore
        check(
            "answers and marks: confirmation is never restylable or hidden by show steps",
            stillThere && frameSame && controller.question(forID: id) == "Send this message?"
        )
        panel.cancelOperation(nil)
        let deniedClosed = denied == 1 && !controller.list().contains { $0.id == id }

        let allowID = controller.showConfirmation(
            question: "Delete the file?",
            anchor: .pointer,
            onAllow: { allowed += 1 }
        )
        if let allowPanel = controller.window(forID: allowID) {
            if let event = NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [.command],
                timestamp: 0,
                windowNumber: allowPanel.windowNumber,
                context: nil,
                characters: "\r",
                charactersIgnoringModifiers: "\r",
                isARepeat: false,
                keyCode: 36
            ) {
                allowPanel.keyDown(with: event)
            }
        }
        check(
            "answers and marks: Esc denies and Command-Return allows",
            deniedClosed && allowed == 1 && !controller.list().contains { $0.id == allowID }
        )
    }

    // MARK: Marks

    private static func markRules(_ check: (String, Bool) -> Void) {
        let windowA = CGRect(x: 100, y: 100, width: 800, height: 600)
        let (controller, companion) = makeController(windowFrame: windowA)
        defer {
            controller.clear()
            companion.panel.orderOut(nil)
        }
        let id = controller.show(.box(target: .element(1), size: nil, label: "Field"), anchor: .pointer)
        check(
            "answers and marks: marks draw in the companion overlay and clip to the window",
            companion.markIDs() == [id]
                && companion.mark(forID: id)?.kind == .box
                && companion.markClipRect == windowA
                && companion.contentView.subviews.contains { $0.layer?.mask != nil }
                && companion.panel.sharingType == .none
        )
        check(
            "answers and marks: the window frame is followed on a timer only while marks exist",
            controller.isFollowingMarksWindow
        )

        // Pinning, recolouring, moving and removing.
        controller.pin(id)
        controller.edit(id, SurfaceChange(color: "red"))
        controller.edit(id, SurfaceChange(color: "not-a-colour"))
        let color = companion.mark(forID: id)?.colorName
        controller.move(id, .point(CGPoint(x: 360, y: 280)))
        let moved = companion.mark(forID: id)?.rect
        check(
            "answers and marks: pin, edit colour and move apply to marks",
            companion.isMarkPinned(id) && color == "red"
                && moved?.origin == CGPoint(x: 360, y: 280)
                && moved?.size == CGSize(width: 120, height: 40)
        )

        // Following the window shifts every mark by the same delta.
        let windowB = windowA.offsetBy(dx: 45, dy: 30)
        controller.windowFrameProvider = { windowB }
        controller.refreshMarksWindow()
        let shifted = companion.markRect(forID: id)
        let shiftedList = controller.list().first { $0.id == id }?.frame
        check(
            "answers and marks: marks follow the window when it moves",
            shifted == moved?.offsetBy(dx: 45, dy: 30)
                && shiftedList == shifted
                && companion.markClipRect == windowB
        )
        controller.erase(id)
        check(
            "answers and marks: the follow timer stops when the last mark goes",
            !controller.isFollowingMarksWindow && companion.markClipRect == nil
        )

        // Every mark kind.
        let all: [Step] = [
            .point(target: .element(1), label: "Here"),
            .circle(target: .element(1), radius: 30),
            .highlight(target: .element(1), size: CGSize(width: 120, height: 40)),
            .box(target: .element(1), size: CGSize(width: 100, height: 30), label: "Box"),
            .arrow(from: .point(CGPoint(x: 250, y: 250)), to: .point(CGPoint(x: 350, y: 310)), label: "Go"),
            .step(number: 3, target: .element(1), label: "Type"),
            .note(target: .point(CGPoint(x: 300, y: 340)), text: "Note"),
            .note(target: nil, text: "At the pointer"),
        ]
        for step in all {
            _ = controller.show(step, anchor: .pointer)
        }
        check(
            "answers and marks: every mark kind is drawn",
            controller.list().filter { $0.kind == .mark }.count == all.count
                && companion.markIDs().count == all.count
        )

        // Esc clears all marks.
        controller.handleEscape()
        check(
            "answers and marks: Esc clears all marks",
            controller.list().isEmpty && companion.markIDs().isEmpty && !controller.isFollowingMarksWindow
        )

        // Clear leaves a confirmation alone but removes cards and marks.
        let confirmID = controller.showConfirmation(question: "Proceed?", anchor: .pointer, onAllow: {})
        _ = controller.show(.answer(text: "Card", anchor: .pointer), anchor: .pointer)
        _ = controller.show(.point(target: .element(1), label: nil), anchor: .pointer)
        controller.clear()
        check(
            "answers and marks: clear removes cards and marks but never a confirmation",
            controller.list().map(\.id) == [confirmID] && companion.markIDs().isEmpty
        )
        controller.respond(to: confirmID, allow: false)
        check(
            "answers and marks: the confirmation closes after it is answered",
            controller.list().isEmpty
        )
    }

    // MARK: Registry and colours

    private static func registryAndColors(_ check: (String, Bool) -> Void) {
        let (controller, companion) = makeController()
        defer { companion.panel.orderOut(nil) }
        check(
            "answers and marks: the AskSurfaces registry has the live controller",
            AskSurfaceRegistry.current != nil
                && controller.colorNames == SurfaceColorNames.names
                && controller.colorNames.contains("accent")
                && controller.colorNames.contains("red")
        )
        check(
            "answers and marks: system colour names map to semantic colours",
            SurfaceColorPalette.color(named: "accent") == .controlAccentColor
                && SurfaceColorPalette.color(named: "red") == .systemRed
                && SurfaceColorPalette.color(named: "indigo") == .systemIndigo
                && SurfaceColorPalette.color(named: "gray") == .systemGray
                && SurfaceColorPalette.configured("") == nil
                && SurfaceColorPalette.configured("accent") == nil
                && SurfaceColorPalette.configured("teal") == "teal"
        )
    }

    // MARK: View helpers

    private static func firstTextView(in view: NSView?) -> NSTextView? {
        guard let view else { return nil }
        if let textView = view as? NSTextView { return textView }
        for subview in view.subviews {
            if let found = firstTextView(in: subview) { return found }
        }
        return nil
    }

    private static func allButtons(in view: NSView?) -> [NSButton] {
        guard let view else { return [] }
        var result: [NSButton] = []
        if let button = view as? NSButton { result.append(button) }
        for subview in view.subviews {
            result.append(contentsOf: allButtons(in: subview))
        }
        return result
    }

    private static func fontPointSize(of window: NSWindow?) -> CGFloat {
        guard let textView = firstTextView(in: window?.contentView),
              let storage = textView.textStorage, storage.length > 0
        else { return 0 }
        let font = storage.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        return font?.pointSize ?? 0
    }

    private static func pump(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    // MARK: Evidence

    private static func captureShots(in directory: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let savedFallback = GlassSurface.forcesFallback
        GlassSurface.forcesFallback = true
        defer { GlassSurface.forcesFallback = savedFallback }
        let appearances: [DesignRenderChecks.Appearance] = [.dark, .light]
        for appearance in appearances {
            cardShot(appearance: appearance, directory: directory)
            confirmationShot(appearance: appearance, directory: directory)
            markShots(appearance: appearance, directory: directory)
        }
    }

    private static func cardShot(appearance: DesignRenderChecks.Appearance, directory: URL) {
        let (controller, companion) = makeController()
        let markdown = """
        # Rename the file

        Select **Rename** in the menu, then type `notes-final.md` and press Return.

        - Keep the extension
        - The path stays the same
        """
        let id = controller.show(.answer(text: markdown, anchor: .pointer), anchor: .pointer)
        if let panel = controller.window(forID: id), let content = panel.contentView {
            let size = content.frame.size
            content.removeFromSuperview()
            snapshot(content, size: size, appearance: appearance, name: "ask-card-\(appearance.name)", in: directory)
        }
        controller.clear()
        companion.panel.orderOut(nil)
    }

    private static func confirmationShot(appearance: DesignRenderChecks.Appearance, directory: URL) {
        let (controller, companion) = makeController()
        let id = controller.showConfirmation(
            question: "Send this message to the team?",
            anchor: .pointer,
            onAllow: {}
        )
        if let panel = controller.window(forID: id), let content = panel.contentView {
            let size = content.frame.size
            content.removeFromSuperview()
            snapshot(content, size: size, appearance: appearance, name: "ask-confirmation-\(appearance.name)", in: directory)
        }
        controller.respond(to: id, allow: false)
        companion.panel.orderOut(nil)
    }

    private static func markShots(appearance: DesignRenderChecks.Appearance, directory: URL) {
        let marks: [(String, CompanionMark)] = [
            ("point", CompanionMark(id: "capture", kind: .point, rect: CGRect(x: 0, y: 0, width: 80, height: 40), label: "Look here")),
            ("circle", CompanionMark(id: "capture", kind: .circle, rect: CGRect(x: -60, y: -45, width: 120, height: 90))),
            ("highlight", CompanionMark(id: "capture", kind: .highlight, rect: CGRect(x: -80, y: -30, width: 160, height: 60))),
            ("box", CompanionMark(id: "capture", kind: .box, rect: CGRect(x: -80, y: -30, width: 160, height: 60), label: "Name field")),
            ("arrow", CompanionMark(id: "capture", kind: .arrow, rect: CGRect(x: -120, y: -50, width: 180, height: 70), label: "Next")),
            ("step", CompanionMark(id: "capture", kind: .step, rect: CGRect(x: -40, y: -25, width: 80, height: 50), label: "Type the name", number: 2)),
            ("note", CompanionMark(id: "capture", kind: .note, rect: CGRect(x: 0, y: 0, width: 0, height: 0), label: "Remember the path")),
        ]
        for (name, template) in marks {
            let companion = CompanionOverlay(
                settings: AskDisplaySettings(companionSpeed: .off, companionColor: "accent"),
                markFade: 60
            )
            companion.reduceMotionProvider = { true }
            companion.show()
            let origin = companion.panel.frame.origin
            var mark = template
            mark.rect = mark.rect.offsetBy(dx: origin.x + 210, dy: origin.y + 100)
            companion.setMark(mark, pinned: true)
            let content = companion.contentView
            snapshot(content, size: CGSize(width: 420, height: 200), appearance: appearance, name: "ask-mark-\(name)-\(appearance.name)", in: directory)
            companion.clear()
            companion.panel.orderOut(nil)
        }
    }

    private static func snapshot(
        _ view: NSView,
        size: CGSize,
        appearance: DesignRenderChecks.Appearance,
        name: String,
        in directory: URL
    ) {
        let container = NSView(frame: CGRect(origin: .zero, size: size))
        container.appearance = appearance.appearance
        container.wantsLayer = true
        appearance.appearance.performAsCurrentDrawingAppearance {
            let color = DesignTokens.Surface.window.usingColorSpace(.sRGB) ?? .windowBackgroundColor
            container.layer?.backgroundColor = color.withAlphaComponent(1).cgColor
        }
        view.frame = container.bounds
        view.autoresizingMask = [.width, .height]
        container.addSubview(view)
        view.layoutSubtreeIfNeeded()
        let shot = DesignRenderChecks.snapshot(container, appearance: appearance)
        DesignRenderChecks.save(shot, name, in: directory)
    }
}
