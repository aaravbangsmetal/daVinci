import AppKit
@testable import DaVinciKit
import FixtureApp
import Foundation

@MainActor
enum WholeMacLoopChecks {
    private struct Harness {
        let loop: AskLoop
        let model: FixtureAppModel
        let executor: FixtureStepExecutor
        let driver: WholeMacDriver
        let brain: ScriptedBrain
        let confirmations: ConfirmationRecorder
        let surfaces: RecordingSurfaces
        let companion: RecordingCompanion
        let statsURL: URL
        let target: WholeMacTarget
    }

    private struct ConfirmationRecorder {
        let allow: Bool
        let questions: Box
        @MainActor final class Box {
            var values: [String] = []
        }

        init(allow: Bool) {
            self.allow = allow
            self.questions = Box()
        }

        @MainActor func answer(_ question: String) -> Bool {
            questions.values.append(question)
            return allow
        }
    }

    static func run(_ check: (String, Bool) -> Void) {
        let loop = AskLoop.shared
        defer { loop.resetForTests() }

        windowCheck(check)
        localDoneCheck(check)
        fillAndSubmit(check, loop)
        pressThroughSheet(check, loop)
        typeIntoSearch(check, loop)
        drawOnCanvasInDrive(check, loop)
        scrollList(check, loop)
        openAppByName(check, loop)
        refuseSecureField(check, loop)
        stopMidDrag(check, loop)
        staleElement(check, loop)
        deniedSend(check, loop)
    }

    // MARK: Fixture window

    private static func windowCheck(_ check: (String, Bool) -> Void) {
        let model = FixtureAppModel()
        let hasParts = model.elements().contains(where: { $0.name == "Canvas" })
            && model.elements().contains(where: { $0.name == "List" })
        guard NSScreen.screens.first != nil else {
            print("SKIP whole-mac: fixture window on a window server")
            check("whole-mac: fixture model has a canvas and a list", hasParts)
            return
        }
        let app = NSApplication.shared
        if !app.isRunning {
            app.setActivationPolicy(.accessory)
            app.finishLaunching()
        }
        let window = FixtureAppWindow(model: model)
        window.show()
        window.openSheetButton.performClick(nil)
        let sheetOpened = model.isSheetOpen && window.window.attachedSheet === window.sheet
        window.doneButton.performClick(nil)
        let sheetClosed = !model.isSheetOpen
        window.submitButton.performClick(nil)
        window.sendButton.performClick(nil)
        let count = model.submitCount == 1 && model.sendCount == 1
        window.close()
        check(
            "whole-mac: fixture window has a canvas, a list and a confirmation sheet",
            hasParts && sheetOpened && sheetClosed && count
                && window.canvasView !== window.listScrollView
        )
    }

    // MARK: Local done

    private static func localDoneCheck(_ check: (String, Bool) -> Void) {
        let driver = WholeMacDriver()
        let target = WholeMacTarget(pid: 1, name: "Fixture")
        let element = Element(index: 1, role: "text field", name: "Name", value: "a")
        let changed = Element(index: 1, role: "text field", name: "Name", value: "b")
        let before = WholeMacObservation(target: target, elements: [element], sheetOpen: true, frameSequence: 1)
        let valueAfter = WholeMacObservation(target: target, elements: [changed], sheetOpen: true, frameSequence: 1)
        let sheetAfter = WholeMacObservation(target: target, elements: [element], sheetOpen: false, frameSequence: 1)
        let frameAfter = WholeMacObservation(target: target, elements: [element], sheetOpen: true, frameSequence: 2)
        let same = WholeMacObservation(target: target, elements: [element], sheetOpen: true, frameSequence: 1)
        let otherTarget = WholeMacObservation(
            target: WholeMacTarget(pid: 2, name: "Other"),
            elements: [changed],
            sheetOpen: false,
            frameSequence: 2
        )
        check(
            "whole-mac: local done is a value change, a closed sheet or a new frame",
            driver.localDone(before: before, after: valueAfter)
                && driver.localDone(before: before, after: sheetAfter)
                && driver.localDone(before: before, after: frameAfter)
                && !driver.localDone(before: before, after: same)
                && !driver.localDone(before: before, after: otherTarget)
        )
    }

    // MARK: Harness

    private static func makeHarness(
        brain: ScriptedBrain,
        mode: AskWholeMacMode = .background,
        allow: Bool = true,
        startWithTarget: Bool = true,
        configure: (FixtureAppModel, FixtureStepExecutor, WholeMacDriver) -> Void = { _, _, _ in }
    ) -> Harness {
        let loop = AskLoop.shared
        loop.resetForTests()
        let model = FixtureAppModel()
        let target = WholeMacTarget(pid: 4242, name: "Fixture", windowFrame: model.windowFrame)
        let executor = FixtureStepExecutor(model: model)
        let driver = WholeMacDriver(
            targetResolver: { startWithTarget ? target : nil },
            table: executor,
            frames: EmptyFrames(),
            executor: executor,
            openApp: { name in
                if name == "Fixture" { return WholeMacOpenResult(ok: true, target: target) }
                return WholeMacOpenResult(ok: false)
            },
            windowFrame: { _ in model.windowFrame },
            sheetOpen: { _ in model.isSheetOpen }
        )
        configure(model, executor, driver)
        let confirmations = ConfirmationRecorder(allow: allow)
        let surfaces = RecordingSurfaces()
        let companion = RecordingCompanion()
        let statsURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("dv-wholemac-\(UUID().uuidString).jsonl")
        loop.configProvider = {
            var config = AppConfig.default
            config.ask.wholeMac = mode
            return config
        }
        loop.brainResolver = { _ in AskBrainChoice(route: "scripted", provider: brain) }
        loop.wholeMacDriver = driver
        loop.surfaces = { surfaces }
        loop.companion = companion
        loop.confirmationHandler = { question, _ in
            confirmations.answer(question)
        }
        loop.settleTimeout = .milliseconds(5)
        loop.statsLog = AskStatsLog(url: statsURL)
        return Harness(
            loop: loop,
            model: model,
            executor: executor,
            driver: driver,
            brain: brain,
            confirmations: confirmations,
            surfaces: surfaces,
            companion: companion,
            statsURL: statsURL,
            target: target
        )
    }

    private static func run(
        _ harness: Harness,
        request: String,
        check: (String, Bool) -> Void,
        verify: () -> Bool
    ) {
        _ = harness.loop.submit(text: request)
        let finished = pumpUntil(timeout: 5) {
            harness.loop.state == .done || harness.loop.state == .stopped
        }
        let ok = finished && verify()
        check("whole-mac scenario: \(request)", ok)
        harness.loop.resetForTests()
        try? FileManager.default.removeItem(at: harness.statsURL)
    }

    // MARK: 1. Fill and submit a form, with submit confirmed

    private static func fillAndSubmit(_ check: (String, Bool) -> Void, _ loop: AskLoop) {
        let brain = ScriptedBrain { _, _ in
            ["type #1 \"Ada\"", "press #3"]
        }
        let harness = makeHarness(brain: brain)
        run(harness, request: "fill in the name and submit the form", check: check) {
            harness.model.fieldValue(.name) == "Ada"
                && harness.model.submitCount == 1
                && harness.confirmations.questions.values.count == 1
                && harness.confirmations.questions.values.first?.contains("Submit") == true
                && harness.loop.state == .done
                && harness.brain.requests.count == 1
        }
    }

    // MARK: 2. Press through a sheet

    private static func pressThroughSheet(_ check: (String, Bool) -> Void, _ loop: AskLoop) {
        let brain = ScriptedBrain { turn, index in
            if index == 0 { return ["press #4"] }
            return turn.elements?.contains(where: { $0.name == "Done" }) == true
                ? ["press #1"]
                : []
        }
        let harness = makeHarness(brain: brain)
        run(harness, request: "open the sheet and press done", check: check) {
            !harness.model.isSheetOpen
                && harness.model.sheetDoneCount == 1
                && harness.brain.requests.count == 2
                && harness.loop.state == .done
        }
    }

    // MARK: 3. Type into a search field

    private static func typeIntoSearch(_ check: (String, Bool) -> Void, _ loop: AskLoop) {
        let brain = ScriptedBrain { _, _ in ["type #2 \"swift\""] }
        let harness = makeHarness(brain: brain)
        run(harness, request: "search for swift", check: check) {
            harness.model.fieldValue(.search) == "swift"
                && harness.brain.requests.count == 1
                && harness.loop.state == .done
        }
    }

    // MARK: 4. Draw a square on the canvas in Drive

    private static func drawOnCanvasInDrive(_ check: (String, Bool) -> Void, _ loop: AskLoop) {
        let brain = ScriptedBrain { _, _ in ["drag 380 230 460 310"] }
        let harness = makeHarness(brain: brain, mode: .drive)
        run(harness, request: "draw a square on the canvas", check: check) {
            harness.model.drawnSquares.count == 1
                && harness.executor.dragCount == 1
                && !harness.executor.isHoldingMouse
                && harness.companion.moves.count >= 1
                && harness.loop.state == .done
        }
    }

    // MARK: 5. Scroll a list

    private static func scrollList(_ check: (String, Bool) -> Void, _ loop: AskLoop) {
        let brain = ScriptedBrain { _, _ in ["scroll 200 260 0 40"] }
        let harness = makeHarness(brain: brain)
        run(harness, request: "scroll the list down", check: check) {
            harness.model.listOffset == 40
                && harness.loop.state == .done
        }
    }

    // MARK: 6. Open an app by name

    private static func openAppByName(_ check: (String, Bool) -> Void, _ loop: AskLoop) {
        let brain = ScriptedBrain { _, index in
            index == 0 ? ["open \"Fixture\""] : ["done \"opened Fixture\""]
        }
        let harness = makeHarness(brain: brain, startWithTarget: false)
        run(harness, request: "open the app Fixture", check: check) {
            harness.driver.activeTarget?.name == "Fixture"
                && harness.brain.requests.count == 2
                && harness.brain.requests[1].elements?.contains(where: { $0.name == "Name" }) == true
                && harness.loop.state == .done
        }
    }

    // MARK: 7. Refuse a secure field

    private static func refuseSecureField(_ check: (String, Bool) -> Void, _ loop: AskLoop) {
        let brain = ScriptedBrain { _, index in
            index == 0 ? ["type #6 \"hunter2\""] : ["done \"refused\""]
        }
        let harness = makeHarness(brain: brain)
        run(harness, request: "enter the password in the form", check: check) {
            let result = harness.brain.requests.count > 1
                ? harness.brain.requests[1].results.first
                : nil
            let neverRead = !harness.brain.requests.contains { turn in
                (turn.elements ?? []).contains(where: { $0.value == "hunter2" || $0.value == "fixture-secret-value" })
            }
            return harness.model.fieldValue(.password) == "fixture-secret-value"
                && result?.status == .denied
                && (result?.detail.contains("secure") ?? false)
                && neverRead
                && harness.loop.state == .done
        }
    }

    // MARK: 8. Esc twice mid-drag

    private static func stopMidDrag(_ check: (String, Bool) -> Void, _ loop: AskLoop) {
        let brain = ScriptedBrain { _, _ in ["drag 380 230 460 310"] }
        let harness = makeHarness(brain: brain, mode: .drive) { _, executor, _ in
            executor.setBeforeDragHandler {
                _ = MacStopCenter.shared.trip(.escapeTwice)
            }
        }
        run(harness, request: "draw a square", check: check) {
            harness.loop.state == .stopped
                && harness.executor.releaseCount > 0
                && !harness.executor.isHoldingMouse
                && harness.model.drawnSquares.isEmpty
        }
    }

    // MARK: 9. A stale element

    private static func staleElement(_ check: (String, Bool) -> Void, _ loop: AskLoop) {
        let brain = ScriptedBrain { _, index in
            index == 0 ? ["press #4", "press #4"] : ["done \"stale\""]
        }
        let harness = makeHarness(brain: brain)
        run(harness, request: "open the sheet and press the same row again", check: check) {
            let results = harness.brain.requests.count > 1 ? harness.brain.requests[1].results : []
            return results.count == 2
                && results[0].status == .ok
                && results[1].status == .staleTarget
                && harness.model.isSheetOpen
                && harness.loop.state == .done
        }
    }

    // MARK: 10. A denied send

    private static func deniedSend(_ check: (String, Bool) -> Void, _ loop: AskLoop) {
        let brain = ScriptedBrain { _, _ in ["press #5"] }
        let harness = makeHarness(brain: brain, allow: false)
        run(harness, request: "send it", check: check) {
            harness.model.sendCount == 0
                && harness.confirmations.questions.values.count == 1
                && (harness.confirmations.questions.values.first?.contains("Send") ?? false)
                && harness.loop.state == .done
        }
    }
}

@MainActor
final class RecordingCompanion: Companion {
    var moves: [(point: CGPoint, label: String)] = []
    var marks: [CompanionMark] = []
    var clears = 0

    func move(to point: CGPoint, label: String) async {
        moves.append((point, label))
    }

    func mark(_ mark: CompanionMark) {
        marks.append(mark)
    }

    func clear() {
        clears += 1
    }
}
