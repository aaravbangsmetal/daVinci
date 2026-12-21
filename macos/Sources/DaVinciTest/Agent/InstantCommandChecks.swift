import CoreGraphics
import DaVinciKit
import Dispatch
import Foundation

@MainActor
enum InstantCommandChecks {
    static func run(_ check: (String, Bool) -> Void) {
        catalogAndNormalization(check)
        corpusAccuracy(check)
        surfaceExecution(check)
        latencyBudget(check)
    }

    // MARK: Catalog coverage & normalization

    private static func catalogAndNormalization(_ check: (String, Bool) -> Void) {
        let matcher = InstantCommandMatcher(colorNames: SurfaceColorNames.names)
        check("instant commands: table generated with >= 150 phrases", matcher.phraseCount >= 150)

        check(
            "instant commands: normalization strips punctuation and polite fillers",
            InstantCommandMatcher.normalize("  Can you please, split right?!  ") == "split right"
        )
        check(
            "instant commands: normalization strips trailing fillers",
            InstantCommandMatcher.normalize("Compact spacing, please!") == "compact spacing"
        )

        // Every ShortcutAction is reachable by at least its catalog phrasing.
        var missingActions: [String] = []
        for action in ShortcutAction.allCases {
            let cleanTitle = action.title.replacingOccurrences(of: "\u{2026}", with: "")
            let probe: String
            if action.group == .settings {
                probe = cleanTitle.lowercased().contains("settings") ? cleanTitle : "\(cleanTitle) settings"
            } else {
                probe = cleanTitle
            }
            guard let matched = matcher.match(probe), matched.command == .action(action) else {
                missingActions.append(action.rawValue)
                continue
            }
        }
        check(
            "instant commands: every ShortcutAction (\(ShortcutAction.allCases.count)) resolves via catalog",
            missingActions.isEmpty
        )
        if !missingActions.isEmpty {
            print("  missing actions: \(missingActions.joined(separator: ", "))")
        }

        // Dynamic colour list comes from AskSurfaces.colorNames, not a hardcoded list.
        let customMatcher = InstantCommandMatcher(colorNames: ["amber", "slate"])
        check(
            "instant commands: uses injected AskSurfaces.colorNames for surface color",
            customMatcher.match("make it amber")?.command == .surface(.color("amber"))
        )
        check(
            "instant commands: uses injected AskSurfaces.colorNames for pointer color",
            customMatcher.match("make your pointer slate")?.command
                == .setting(key: "ask.companion.color", value: "slate")
        )
        check(
            "instant commands: rejects colors absent from AskSurfaces.colorNames",
            customMatcher.match("make it indigo") == nil
        )
    }

    // MARK: 120-phrase corpus accuracy (<= 2% misfires)

    private struct CorpusCase {
        let phrase: String
        let expected: InstantCommand?
    }

    private static func corpusAccuracy(_ check: (String, Bool) -> Void) {
        let matcher = InstantCommandMatcher(colorNames: SurfaceColorNames.names)
        let scroll = InstantCommandMatcher.defaultScrollDelta

        let corpus: [CorpusCase] = [
            // --- Catalog actions & group verb phrasings (32) ---
            CorpusCase(phrase: "split right", expected: .action(.splitRight)),
            CorpusCase(phrase: "split this right", expected: .action(.splitRight)),
            CorpusCase(phrase: "please split right", expected: .action(.splitRight)),
            CorpusCase(phrase: "can you split pane right", expected: .action(.splitRight)),
            CorpusCase(phrase: "split down", expected: .action(.splitDown)),
            CorpusCase(phrase: "split this down", expected: .action(.splitDown)),
            CorpusCase(phrase: "split left", expected: .action(.splitLeft)),
            CorpusCase(phrase: "split up", expected: .action(.splitUp)),
            CorpusCase(phrase: "close pane", expected: .action(.closePane)),
            CorpusCase(phrase: "close this pane", expected: .action(.closePane)),
            CorpusCase(phrase: "reopen closed pane", expected: .action(.reopenClosedPane)),
            CorpusCase(phrase: "zoom pane", expected: .action(.zoomPane)),
            CorpusCase(phrase: "equalize panes", expected: .action(.equalizePanes)),
            CorpusCase(phrase: "focus left", expected: .action(.focusLeft)),
            CorpusCase(phrase: "focus right", expected: .action(.focusRight)),
            CorpusCase(phrase: "focus up", expected: .action(.focusUp)),
            CorpusCase(phrase: "focus down", expected: .action(.focusDown)),
            CorpusCase(phrase: "next pane", expected: .action(.focusNextPane)),
            CorpusCase(phrase: "previous pane", expected: .action(.focusPreviousPane)),
            CorpusCase(phrase: "new session", expected: .action(.newTab)),
            CorpusCase(phrase: "new tab", expected: .action(.newTab)),
            CorpusCase(phrase: "close session", expected: .action(.closeSession)),
            CorpusCase(phrase: "next session", expected: .action(.nextTab)),
            CorpusCase(phrase: "previous session", expected: .action(.previousTab)),
            CorpusCase(phrase: "new window", expected: .action(.newWindow)),
            CorpusCase(phrase: "close window", expected: .action(.closeWindow)),
            CorpusCase(phrase: "toggle full screen", expected: .action(.toggleFullScreen)),
            CorpusCase(phrase: "enter full screen", expected: .action(.toggleFullScreen)),
            CorpusCase(phrase: "open settings", expected: .action(.settings)),
            CorpusCase(phrase: "open terminal settings", expected: .action(.settingsTerminal)),
            CorpusCase(phrase: "command palette", expected: .action(.commandPalette)),
            CorpusCase(phrase: "scroll to bottom", expected: .action(.scrollToBottom)),

            // --- Font size & toggle phrasings (15) ---
            CorpusCase(phrase: "bigger font", expected: .action(.increaseFontSize)),
            CorpusCase(phrase: "font bigger", expected: .action(.increaseFontSize)),
            CorpusCase(phrase: "zoom in text", expected: .action(.increaseFontSize)),
            CorpusCase(phrase: "make text bigger", expected: .action(.increaseFontSize)),
            CorpusCase(phrase: "increase font size", expected: .action(.increaseFontSize)),
            CorpusCase(phrase: "smaller font", expected: .action(.decreaseFontSize)),
            CorpusCase(phrase: "font smaller", expected: .action(.decreaseFontSize)),
            CorpusCase(phrase: "zoom out text", expected: .action(.decreaseFontSize)),
            CorpusCase(phrase: "reset font size", expected: .action(.resetFontSize)),
            CorpusCase(phrase: "turn on glass panes", expected: .setting(key: "pane.material", value: "glass")),
            CorpusCase(phrase: "glass panes off", expected: .setting(key: "pane.material", value: "paper")),
            CorpusCase(phrase: "turn off dim inactive panes", expected: .setting(key: "pane.dimInactive", value: "false")),
            CorpusCase(phrase: "dim inactive panes on", expected: .setting(key: "pane.dimInactive", value: "true")),
            CorpusCase(phrase: "enable copy on select", expected: .setting(key: "terminal.copyOnSelect", value: "true")),
            CorpusCase(phrase: "disable tint with theme", expected: .setting(key: "window.tintWithTheme", value: "false")),

            // --- Config schema enum phrases & Ask defaults (19) ---
            CorpusCase(phrase: "compact spacing", expected: .setting(key: "pane.spacing", value: "compact")),
            CorpusCase(phrase: "comfortable spacing", expected: .setting(key: "pane.spacing", value: "comfortable")),
            CorpusCase(phrase: "dark appearance", expected: .setting(key: "appearance", value: "dark")),
            CorpusCase(phrase: "light appearance", expected: .setting(key: "appearance", value: "light")),
            CorpusCase(phrase: "system appearance", expected: .setting(key: "appearance", value: "system")),
            CorpusCase(phrase: "switch to dark mode", expected: .setting(key: "appearance", value: "dark")),
            CorpusCase(phrase: "paper panes", expected: .setting(key: "pane.material", value: "paper")),
            CorpusCase(phrase: "glass panes", expected: .setting(key: "pane.material", value: "glass")),
            CorpusCase(phrase: "pane header controls always", expected: .setting(key: "pane.headerControls", value: "always")),
            CorpusCase(phrase: "pane header controls focused", expected: .setting(key: "pane.headerControls", value: "focused")),
            CorpusCase(phrase: "block cursor", expected: .setting(key: "terminal.cursor.style", value: "block")),
            CorpusCase(phrase: "bar cursor", expected: .setting(key: "terminal.cursor.style", value: "bar")),
            CorpusCase(phrase: "underline cursor", expected: .setting(key: "terminal.cursor.style", value: "underline")),
            CorpusCase(phrase: "accent cursor", expected: .setting(key: "terminal.cursor.color", value: "accent")),
            CorpusCase(phrase: "cursor blink off", expected: .setting(key: "terminal.cursor.blink", value: "off")),
            CorpusCase(phrase: "fast cursor blink", expected: .setting(key: "terminal.cursor.blink", value: "fast")),
            CorpusCase(phrase: "always show answers bigger", expected: .setting(key: "ask.answer.textSize", value: "large")),
            CorpusCase(phrase: "make your pointer orange", expected: .setting(key: "ask.companion.color", value: "orange")),
            CorpusCase(phrase: "fast pointer", expected: .setting(key: "ask.companion.speed", value: "fast")),

            // --- Mac instant lines (14) ---
            CorpusCase(phrase: "scroll down", expected: .step(.scroll(at: .zero, dx: 0, dy: -scroll))),
            CorpusCase(phrase: "scroll up", expected: .step(.scroll(at: .zero, dx: 0, dy: scroll))),
            CorpusCase(phrase: "scroll left", expected: .step(.scroll(at: .zero, dx: -scroll, dy: 0))),
            CorpusCase(phrase: "scroll right", expected: .step(.scroll(at: .zero, dx: scroll, dy: 0))),
            CorpusCase(phrase: "press cmd t", expected: .step(.key("cmd+t"))),
            CorpusCase(phrase: "press command shift p", expected: .step(.key("cmd+shift+p"))),
            CorpusCase(phrase: "press ctrl c", expected: .step(.key("ctrl+c"))),
            CorpusCase(phrase: "press escape", expected: .step(.key("escape"))),
            CorpusCase(phrase: "press enter", expected: .step(.key("return"))),
            CorpusCase(phrase: "open Safari", expected: .step(.open("Safari"))),
            CorpusCase(phrase: "please open System Settings", expected: .step(.open("System Settings"))),
            CorpusCase(phrase: "open https://example.com", expected: .step(.open("https://example.com"))),
            CorpusCase(phrase: "type hello", expected: .step(.typeText("hello"))),
            CorpusCase(phrase: "can you type Hello, World!", expected: .step(.typeText("Hello, World!"))),

            // --- Surface control phrases (15) ---
            CorpusCase(phrase: "bigger", expected: .surface(.resize(bigger: true))),
            CorpusCase(phrase: "smaller", expected: .surface(.resize(bigger: false))),
            CorpusCase(phrase: "make it bigger", expected: .surface(.resize(bigger: true))),
            CorpusCase(phrase: "make it smaller", expected: .surface(.resize(bigger: false))),
            CorpusCase(phrase: "close that", expected: .surface(.close)),
            CorpusCase(phrase: "pin that", expected: .surface(.pin)),
            CorpusCase(phrase: "copy that", expected: .surface(.copy)),
            CorpusCase(phrase: "insert it", expected: .surface(.insert)),
            CorpusCase(phrase: "make it indigo", expected: .surface(.color("indigo"))),
            CorpusCase(phrase: "make it red", expected: .surface(.color("red"))),
            CorpusCase(phrase: "move it left", expected: .surface(.move(.left))),
            CorpusCase(phrase: "move it right", expected: .surface(.move(.right))),
            CorpusCase(phrase: "move it up", expected: .surface(.move(.up))),
            CorpusCase(phrase: "move it down", expected: .surface(.move(.down))),
            CorpusCase(phrase: "clear everything", expected: .surface(.clearAll)),

            // --- Fuzzy typo tolerance (5) ---
            CorpusCase(phrase: "splt right", expected: .action(.splitRight)),
            CorpusCase(phrase: "compct spacing", expected: .setting(key: "pane.spacing", value: "compact")),
            CorpusCase(phrase: "dark apearance", expected: .setting(key: "appearance", value: "dark")),
            CorpusCase(phrase: "incrase font size", expected: .action(.increaseFontSize)),
            CorpusCase(phrase: "clse pane", expected: .action(.closePane)),

            // --- Negative cases that must route to the brain (25) ---
            CorpusCase(phrase: "split this and run the tests on the right and make the font bigger", expected: nil),
            CorpusCase(phrase: "split right and open Safari", expected: nil),
            CorpusCase(phrase: "copy that and paste it in Slack", expected: nil),
            CorpusCase(phrase: "open Safari and search for weather", expected: nil),
            CorpusCase(phrase: "why did the build fail", expected: nil),
            CorpusCase(phrase: "what is running in this pane", expected: nil),
            CorpusCase(phrase: "how do I rebase my branch", expected: nil),
            CorpusCase(phrase: "where is the socket file stored", expected: nil),
            CorpusCase(phrase: "explain this compiler error", expected: nil),
            CorpusCase(phrase: "summarize the last fifty lines", expected: nil),
            CorpusCase(phrase: "fix the failing unit tests", expected: nil),
            CorpusCase(phrase: "refactor the protocol decoder", expected: nil),
            CorpusCase(phrase: "debug the hanging PTY test", expected: nil),
            CorpusCase(phrase: "write a migration guide for v2", expected: nil),
            CorpusCase(phrase: "tell me what changed since main", expected: nil),
            CorpusCase(phrase: "press the blue submit button in Chrome", expected: nil),
            CorpusCase(phrase: "open the file I edited yesterday", expected: nil),
            CorpusCase(phrase: "open a new pull request on GitHub", expected: nil),
            CorpusCase(phrase: "make it faster", expected: nil),
            CorpusCase(phrase: "make it work", expected: nil),
            CorpusCase(phrase: "make it chartreuse", expected: nil),
            CorpusCase(phrase: "scroll to the error in the logs", expected: nil),
            CorpusCase(phrase: "type your password into the login box", expected: nil),
            CorpusCase(phrase: "turn on live mode", expected: nil),
            CorpusCase(phrase: "enable whole mac drive mode", expected: nil),
        ]

        check("instant commands: corpus has at least 120 phrases (\(corpus.count))", corpus.count >= 120)

        var misfires: [String] = []
        for entry in corpus {
            let actual = matcher.match(entry.phrase)?.command
            if actual != entry.expected {
                misfires.append("\"\(entry.phrase)\" -> got \(String(describing: actual)), want \(String(describing: entry.expected))")
            }
        }
        let misfireRate = Double(misfires.count) / Double(corpus.count)
        let pct = String(format: "%.2f", misfireRate * 100)
        check(
            "instant commands: corpus misfire rate <= 2% (\(misfires.count)/\(corpus.count) = \(pct)%)",
            misfireRate <= 0.02
        )
        for line in misfires.prefix(10) {
            print("  misfire: \(line)")
        }
    }

    // MARK: Execution & surface targeting

    @MainActor
    private final class MockSurfaces: AskSurfaces {
        var pointerID: String?
        var newestID: String?
        var colorNames: [String] = SurfaceColorNames.names
        var edits: [(String, SurfaceChange)] = []
        var erased: [String] = []
        var pinned: [String] = []
        var clearedCount = 0

        func show(_ step: Step, anchor: SurfaceAnchor) -> String {
            _ = anchor
            if case .pin(let id) = step {
                pinned.append(id)
                return id
            }
            return ""
        }

        func edit(_ id: String, _ change: SurfaceChange) {
            edits.append((id, change))
        }

        func erase(_ id: String) {
            erased.append(id)
        }

        func clear() {
            clearedCount += 1
        }

        func surfaceUnderPointer() -> String? { pointerID }
        func newest() -> String? { newestID }
    }

    private static func surfaceExecution(_ check: (String, Bool) -> Void) {
        let mock = MockSurfaces()
        mock.pointerID = "card-pointer"
        mock.newestID = "card-newest"

        var ranActions: [ShortcutAction] = []
        var appliedSettings: [(String, String)] = []
        var ranSteps: [Step] = []
        var copiedIDs: [String] = []
        var insertedIDs: [String] = []

        let executor = InstantCommandExecutor(
            surfacesProvider: { mock },
            performAction: { action in
                ranActions.append(action)
                return true
            },
            applySetting: { key, value in
                appliedSettings.append((key, value))
                return true
            },
            performStep: { step in
                ranSteps.append(step)
                return true
            },
            copySurface: { id in
                copiedIDs.append(id)
                return true
            },
            insertSurface: { id in
                insertedIDs.append(id)
                return true
            },
            surfaceFrameProvider: { _ in CGRect(x: 300, y: 400, width: 200, height: 100) }
        )

        // Action, config, and step execution.
        _ = executor.tryRun("split right")
        _ = executor.tryRun("compact spacing")
        _ = executor.tryRun("press cmd t")
        check("instant commands: executes catalog action", ranActions == [.splitRight])
        check(
            "instant commands: applies config setting",
            appliedSettings.count == 1 && appliedSettings[0].0 == "pane.spacing" && appliedSettings[0].1 == "compact"
        )
        check("instant commands: executes Mac step", ranSteps == [.key("cmd+t")])

        // Surface targeting prefers surfaceUnderPointer().
        _ = executor.tryRun("bigger")
        _ = executor.tryRun("make it indigo")
        _ = executor.tryRun("move it right")
        _ = executor.tryRun("pin that")
        _ = executor.tryRun("copy that")
        _ = executor.tryRun("insert it")

        check(
            "instant commands: surface bigger targets pointer surface",
            mock.edits.count == 3
                && mock.edits[0].0 == "card-pointer"
                && mock.edits[0].1.size == "large"
        )
        check(
            "instant commands: surface color targets pointer surface",
            mock.edits.count == 3
                && mock.edits[1].0 == "card-pointer"
                && mock.edits[1].1.color == "indigo"
        )
        check(
            "instant commands: surface move nudges origin right by 120 pt",
            mock.edits.count == 3
                && mock.edits[2].0 == "card-pointer"
                && mock.edits[2].1.anchor == .point(CGPoint(x: 420, y: 400))
        )
        check("instant commands: surface pin routes through AskSurfaces", mock.pinned == ["card-pointer"])
        check("instant commands: surface copy targets pointer surface", copiedIDs == ["card-pointer"])
        check("instant commands: surface insert targets pointer surface", insertedIDs == ["card-pointer"])

        // Falls back to newest() when nothing is under the pointer.
        mock.pointerID = nil
        _ = executor.tryRun("close that")
        check("instant commands: falls back to newest() when pointer is empty", mock.erased == ["card-newest"])

        // Clear everything does not require a target under pointer.
        mock.newestID = nil
        _ = executor.tryRun("clear everything")
        check("instant commands: clear everything calls AskSurfaces.clear()", mock.clearedCount == 1)

        // Brain-bound request returns .unmatched.
        check(
            "instant commands: unmatched request returns .unmatched",
            executor.tryRun("explain why the tests failed") == .unmatched
        )
    }

    // MARK: Latency budget (<= 50 ms p95)

    private static func latencyBudget(_ check: (String, Bool) -> Void) {
        let mock = MockSurfaces()
        mock.newestID = "card-1"
        let executor = InstantCommandExecutor(
            surfacesProvider: { mock },
            performAction: { _ in true },
            applySetting: { _, _ in true },
            performStep: { _ in true },
            copySurface: { _ in true },
            insertSurface: { _ in true },
            surfaceFrameProvider: { _ in CGRect(x: 100, y: 100, width: 200, height: 100) }
        )

        let probes = [
            "split right",
            "can you please split this right",
            "compact spacing",
            "turn on glass panes",
            "bigger font",
            "scroll down",
            "press cmd t",
            "open Safari",
            "type hello",
            "make it indigo",
            "move it left",
            "splt right",
            "compct spacing",
            "explain why the tests failed",
        ]

        var samplesMs: [Double] = []
        samplesMs.reserveCapacity(probes.count * 5)
        for _ in 0..<5 {
            for phrase in probes {
                let start = DispatchTime.now().uptimeNanoseconds
                _ = executor.tryRun(phrase)
                let end = DispatchTime.now().uptimeNanoseconds
                samplesMs.append(Double(end - start) / 1_000_000.0)
            }
        }
        samplesMs.sort()
        let p95Index = min(samplesMs.count - 1, Int(Double(samplesMs.count) * 0.95))
        let p95Ms = samplesMs[p95Index]
        check(
            "instant commands: match+apply p95 <= 50 ms (\(String(format: "%.3f", p95Ms)) ms)",
            p95Ms <= 50.0
        )
    }
}
