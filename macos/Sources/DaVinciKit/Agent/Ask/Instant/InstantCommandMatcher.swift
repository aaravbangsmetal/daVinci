import CoreGraphics
import Foundation
import TerminalView

/// One normalized phrase entry in the instant command table.
public struct InstantCommandEntry: Equatable, Sendable {
    public let phrase: String
    public let command: InstantCommand
    public let selfScore: Int

    public init(phrase: String, command: InstantCommand, selfScore: Int) {
        self.phrase = phrase
        self.command = command
        self.selfScore = selfScore
    }
}

/// Deterministic and high-threshold fuzzy matcher for Ask requests that need no
/// language model (P20.1).
///
/// The table is built from `ShortcutAction.allCases`, the public config enums,
/// and the system colour names published by `AskSurfaces`. Requests that do not
/// match with high confidence return `nil` so the Ask loop routes them to the
/// brain.
public struct InstantCommandMatcher: Sendable {
    /// Minimum ratio of query length to candidate phrase length for fuzzy
    /// fallback. Keeps short words from matching unrelated longer phrases.
    public static let minimumLengthRatio: Double = 0.78
    /// Minimum ratio of `FuzzyMatcher` score to the phrase's non-exact base
    /// score (self-match score minus `FuzzyMatcher`'s 80-point prefix+exact bonus).
    public static let minimumScoreRatio: Double = 0.78
    /// Exact + prefix bonus that `FuzzyMatcher` adds only to full matches.
    private static let fuzzyExactBonus = 80
    /// Minimum normalized score gap over the runner-up command when ambiguous.
    public static let minimumTieMargin: Double = 0.05
    /// Scroll step magnitude (in points) for instant directional scroll lines.
    public static let defaultScrollDelta: Double = 240

    private let exactTable: [String: InstantCommand]
    private let fuzzyEntries: [InstantCommandEntry]
    private let colorNames: Set<String>

    public init(colorNames: [String] = SurfaceColorNames.names) {
        let normalizedColors = colorNames
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        self.colorNames = Set(normalizedColors)

        var exact: [String: InstantCommand] = [:]
        var entries: [InstantCommandEntry] = []

        func register(_ rawPhrase: String, _ command: InstantCommand, _ fuzzy: Bool) {
            let phrase = Self.normalize(rawPhrase)
            guard !phrase.isEmpty else { return }
            if exact[phrase] == nil {
                exact[phrase] = command
                if fuzzy, let selfMatch = FuzzyMatcher.match(phrase, in: phrase), selfMatch.score > 0 {
                    let baseScore = max(1, selfMatch.score - Self.fuzzyExactBonus)
                    entries.append(
                        InstantCommandEntry(
                            phrase: phrase,
                            command: command,
                            selfScore: baseScore
                        )
                    )
                }
            }
        }

        Self.populateCatalogActions(register: register)
        Self.populateConfigSchemaPhrases(colorNames: normalizedColors, register: register)
        Self.populateSurfacePhrases(colorNames: normalizedColors, register: register)

        self.exactTable = exact
        self.fuzzyEntries = entries
    }

    /// Number of exact phrases currently indexed in the table.
    public var phraseCount: Int { exactTable.count }

    /// Normalize an input phrase: lowercase, strip ellipsis and punctuation,
    /// collapse whitespace, and strip polite leading/trailing fillers.
    public static func normalize(_ raw: String) -> String {
        let stripped = stripFillersFromNormalized(basicNormalize(raw))
        return stripped
    }

    /// Match a raw spoken or typed request. Returns `nil` when the request
    /// should go to the brain instead of running locally.
    public func match(_ raw: String) -> InstantMatch? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Explicit `type <text>` preserves original casing and punctuation, so
        // check it after stripping only leading polite fillers on the raw text.
        if let typed = matchExplicitType(trimmed) {
            return typed
        }

        let normalized = Self.normalize(trimmed)
        guard !normalized.isEmpty else { return nil }

        // Never intercept multi-step compound requests or open-ended questions.
        if Self.looksLikeBrainRequest(normalized) {
            return nil
        }

        // 1. Exact table match (O(1)).
        if let command = exactTable[normalized] {
            let score = FuzzyMatcher.match(normalized, in: normalized)?.score ?? 100
            return InstantMatch(
                command: command,
                matchedPhrase: normalized,
                score: score,
                isExact: true
            )
        }

        // 2. Structured Mac instant lines (`scroll`, `press`, `open`).
        if let macMatch = matchMacInstantLine(raw: trimmed, normalized: normalized) {
            return macMatch
        }

        // 3. High-threshold fuzzy fallback over the generated table.
        return matchFuzzy(normalized)
    }

    // MARK: Table generation

    private static func populateCatalogActions(
        register: (String, InstantCommand, Bool) -> Void
    ) {
        // Explicit toggle phrases take priority so "turn on glass panes" sets
        // the target value directly rather than blindly flipping state.
        registerTogglePhrases(
            subject: "glass panes",
            key: "pane.material",
            onValue: PaneMaterial.glass.rawValue,
            offValue: PaneMaterial.paper.rawValue,
            register: register
        )
        registerTogglePhrases(
            subject: "dim inactive panes",
            key: "pane.dimInactive",
            onValue: "true",
            offValue: "false",
            register: register
        )
        registerTogglePhrases(
            subject: "pane header controls",
            key: "pane.headerControls",
            onValue: PaneHeaderControls.always.rawValue,
            offValue: PaneHeaderControls.focused.rawValue,
            register: register
        )
        registerTogglePhrases(
            subject: "tint with theme",
            key: "window.tintWithTheme",
            onValue: "true",
            offValue: "false",
            register: register
        )
        registerTogglePhrases(
            subject: "copy on select",
            key: "terminal.copyOnSelect",
            onValue: "true",
            offValue: "false",
            register: register
        )

        // Generate phrases from every ShortcutAction in the catalog.
        for action in ShortcutAction.allCases {
            let cleanTitle = action.title.replacingOccurrences(of: "\u{2026}", with: "")
            let idPhrase = action.rawValue.replacingOccurrences(of: "-", with: " ")

            // Settings pane titles like "Terminal" or "General" are too broad
            // bare; require the "settings" qualifier so bare words never misfire.
            if action.group == .settings {
                let lowerTitle = cleanTitle.lowercased()
                if lowerTitle.contains("settings") {
                    register(cleanTitle, .action(action), true)
                    register("open \(cleanTitle)", .action(action), true)
                } else {
                    register("\(cleanTitle) settings", .action(action), true)
                    register("open \(cleanTitle) settings", .action(action), true)
                    register("show \(cleanTitle) settings", .action(action), true)
                    register("settings \(cleanTitle)", .action(action), true)
                }
                register(idPhrase, .action(action), true)
                continue
            }

            register(cleanTitle, .action(action), true)
            register(idPhrase, .action(action), true)

            // Group-verb phrasings derived from the action's catalog group.
            switch action {
            case .splitRight:
                for phrase in ["split this right", "split pane right", "split vertically"] {
                    register(phrase, .action(action), true)
                }
            case .splitDown:
                for phrase in ["split this down", "split pane down", "split horizontally"] {
                    register(phrase, .action(action), true)
                }
            case .splitLeft:
                for phrase in ["split this left", "split pane left"] {
                    register(phrase, .action(action), true)
                }
            case .splitUp:
                for phrase in ["split this up", "split pane up"] {
                    register(phrase, .action(action), true)
                }
            case .closePane:
                register("close this pane", .action(action), true)
            case .zoomPane:
                for phrase in ["zoom this pane", "unzoom pane", "toggle zoom pane"] {
                    register(phrase, .action(action), true)
                }
            case .reopenClosedPane:
                for phrase in ["reopen pane", "undo close pane", "reopen closed"] {
                    register(phrase, .action(action), true)
                }
            case .focusLeft:
                register("focus left", .action(action), true)
            case .focusRight:
                register("focus right", .action(action), true)
            case .focusUp:
                for phrase in ["focus up", "focus above"] {
                    register(phrase, .action(action), true)
                }
            case .focusDown:
                for phrase in ["focus down", "focus below"] {
                    register(phrase, .action(action), true)
                }
            case .focusNextPane:
                register("next pane", .action(action), true)
            case .focusPreviousPane:
                register("previous pane", .action(action), true)
            case .newTab:
                for phrase in ["open new session", "new tab", "open new tab"] {
                    register(phrase, .action(action), true)
                }
            case .closeSession:
                for phrase in ["close this session", "close tab"] {
                    register(phrase, .action(action), true)
                }
            case .nextTab:
                register("next tab", .action(action), true)
            case .previousTab:
                register("previous tab", .action(action), true)
            case .newWindow:
                register("open new window", .action(action), true)
            case .closeWindow:
                register("close this window", .action(action), true)
            case .toggleFullScreen:
                for phrase in ["full screen", "enter full screen", "exit full screen"] {
                    register(phrase, .action(action), true)
                }
            case .settings:
                for phrase in ["open settings", "show settings", "preferences"] {
                    register(phrase, .action(action), true)
                }
            case .commandPalette:
                for phrase in ["open command palette", "show command palette"] {
                    register(phrase, .action(action), true)
                }
            case .toggleGlassPanes:
                register("toggle glass panes", .action(action), true)
            case .toggleDimInactivePanes:
                register("toggle dim inactive panes", .action(action), true)
            case .togglePaneHeaderControls:
                register("toggle pane header controls", .action(action), true)
            case .increaseFontSize:
                for phrase in [
                    "bigger font",
                    "font bigger",
                    "larger font",
                    "font larger",
                    "bigger text",
                    "text bigger",
                    "make font bigger",
                    "make text bigger",
                    "zoom in",
                    "zoom in text",
                ] {
                    register(phrase, .action(action), true)
                }
            case .decreaseFontSize:
                for phrase in [
                    "smaller font",
                    "font smaller",
                    "smaller text",
                    "text smaller",
                    "make font smaller",
                    "make text smaller",
                    "zoom out",
                    "zoom out text",
                ] {
                    register(phrase, .action(action), true)
                }
            case .resetFontSize:
                for phrase in [
                    "reset font",
                    "reset font size",
                    "default font size",
                    "normal font size",
                    "reset zoom",
                ] {
                    register(phrase, .action(action), true)
                }
            case .find:
                register("find in pane", .action(action), true)
            default:
                break
            }
        }
    }

    private static func registerTogglePhrases(
        subject: String,
        key: String,
        onValue: String,
        offValue: String,
        register: (String, InstantCommand, Bool) -> Void
    ) {
        let onCommand: InstantCommand = .setting(key: key, value: onValue)
        let offCommand: InstantCommand = .setting(key: key, value: offValue)
        for phrase in ["turn on \(subject)", "turn \(subject) on", "\(subject) on", "enable \(subject)"] {
            register(phrase, onCommand, true)
        }
        for phrase in ["turn off \(subject)", "turn \(subject) off", "\(subject) off", "disable \(subject)"] {
            register(phrase, offCommand, true)
        }
    }

    private static func populateConfigSchemaPhrases(
        colorNames: [String],
        register: (String, InstantCommand, Bool) -> Void
    ) {
        // AppearanceMode
        for mode in AppearanceMode.allCases {
            let value = mode.rawValue
            let cmd: InstantCommand = .setting(key: "appearance", value: value)
            for phrase in [
                "\(value) appearance",
                "\(value) mode",
                "use \(value) appearance",
                "switch to \(value) mode",
                "set appearance \(value)",
                "set appearance to \(value)",
            ] {
                register(phrase, cmd, true)
            }
        }

        // PaneSpacing
        for spacing in PaneSpacing.allCases {
            let value = spacing.rawValue
            let cmd: InstantCommand = .setting(key: "pane.spacing", value: value)
            for phrase in [
                "\(value) spacing",
                "\(value) panes",
                "use \(value) spacing",
                "set spacing \(value)",
                "set pane spacing \(value)",
            ] {
                register(phrase, cmd, true)
            }
        }

        // PaneMaterial
        for material in PaneMaterial.allCases {
            let value = material.rawValue
            let cmd: InstantCommand = .setting(key: "pane.material", value: value)
            for phrase in [
                "\(value) panes",
                "\(value) material",
                "use \(value) material",
                "\(value) mode",
                "switch to \(value) panes",
            ] {
                register(phrase, cmd, true)
            }
        }

        // PaneHeaderControls
        for controls in PaneHeaderControls.allCases {
            let value = controls.rawValue
            let cmd: InstantCommand = .setting(key: "pane.headerControls", value: value)
            for phrase in [
                "pane header controls \(value)",
                "header controls \(value)",
            ] {
                register(phrase, cmd, true)
            }
        }

        // CursorColorMode
        for mode in [CursorColorMode.text, .accent] {
            let value = mode.rawValue
            let cmd: InstantCommand = .setting(key: "terminal.cursor.color", value: value)
            for phrase in [
                "\(value) cursor",
                "cursor color \(value)",
                "cursor colour \(value)",
            ] {
                register(phrase, cmd, true)
            }
        }

        // TerminalCursorStyle
        for style in TerminalCursorStyle.allCases {
            let value = style.rawValue
            let cmd: InstantCommand = .setting(key: "terminal.cursor.style", value: value)
            for phrase in [
                "\(value) cursor",
                "cursor style \(value)",
                "use \(value) cursor",
            ] {
                register(phrase, cmd, true)
            }
        }

        // TerminalCursorBlinkSpeed
        for speed in TerminalCursorBlinkSpeed.allCases {
            let value = speed.rawValue
            let cmd: InstantCommand = .setting(key: "terminal.cursor.blink", value: value)
            for phrase in [
                "cursor blink \(value)",
                "\(value) cursor blink",
            ] {
                register(phrase, cmd, true)
            }
        }

        // Ask display defaults (non-person-only config keys).
        let answerSizeAliases: [(String, [String])] = [
            ("small", ["always show answers smaller", "always show answers small", "small answers", "smaller answers by default"]),
            ("regular", ["always show answers regular", "always show answers normal", "regular answers", "normal answers"]),
            ("large", ["always show answers bigger", "always show answers large", "large answers", "bigger answers by default"]),
            ("xlarge", ["always show answers extra large", "extra large answers", "xlarge answers"]),
        ]
        for (sizeValue, phrases) in answerSizeAliases {
            let cmd: InstantCommand = .setting(key: "ask.answer.textSize", value: sizeValue)
            for phrase in phrases {
                register(phrase, cmd, true)
            }
        }

        for speed in ["fast", "normal", "off"] {
            let cmd: InstantCommand = .setting(key: "ask.companion.speed", value: speed)
            register("\(speed) pointer", cmd, true)
            register("pointer \(speed)", cmd, true)
            register("companion speed \(speed)", cmd, true)
        }

        for color in colorNames {
            let cmd: InstantCommand = .setting(key: "ask.companion.color", value: color)
            for phrase in [
                "make your pointer \(color)",
                "make pointer \(color)",
                "set pointer color \(color)",
                "set pointer colour \(color)",
                "pointer color \(color)",
                "pointer colour \(color)",
                "\(color) pointer",
            ] {
                register(phrase, cmd, true)
            }
        }
    }

    private static func populateSurfacePhrases(
        colorNames: [String],
        register: (String, InstantCommand, Bool) -> Void
    ) {
        // Short single-word surface commands match exactly so fuzzy matching
        // never drags unrelated words onto "bigger" or "smaller".
        register("bigger", .surface(.resize(bigger: true)), false)
        register("larger", .surface(.resize(bigger: true)), false)
        register("smaller", .surface(.resize(bigger: false)), false)

        for phrase in ["make it bigger", "make that bigger", "make it larger", "make that larger"] {
            register(phrase, .surface(.resize(bigger: true)), true)
        }
        for phrase in ["make it smaller", "make that smaller"] {
            register(phrase, .surface(.resize(bigger: false)), true)
        }
        for phrase in ["close that", "close it", "dismiss that", "dismiss it", "erase that", "erase it", "hide that", "hide it"] {
            register(phrase, .surface(.close), true)
        }
        for phrase in ["pin that", "pin it", "keep that", "keep it"] {
            register(phrase, .surface(.pin), true)
        }
        for phrase in ["copy that", "copy it", "copy answer", "copy the answer"] {
            register(phrase, .surface(.copy), true)
        }
        for phrase in ["insert it", "insert that", "insert answer", "insert the answer"] {
            register(phrase, .surface(.insert), true)
        }
        for phrase in ["clear everything", "clear all", "clear marks", "clear cards", "erase everything", "dismiss everything"] {
            register(phrase, .surface(.clearAll), true)
        }
        for direction in SurfaceDirection.allCases {
            let dir = direction.rawValue
            for phrase in ["move it \(dir)", "move that \(dir)"] {
                register(phrase, .surface(.move(direction)), true)
            }
        }
        for color in colorNames {
            let cmd: InstantCommand = .surface(.color(color))
            for phrase in [
                "make it \(color)",
                "make that \(color)",
                "color it \(color)",
                "colour it \(color)",
                "turn it \(color)",
                "change it to \(color)",
            ] {
                register(phrase, cmd, true)
            }
        }
    }

    // MARK: Structured Mac instant lines

    private func matchExplicitType(_ raw: String) -> InstantMatch? {
        let trimmed = Self.stripLeadingFillersPreservingCase(raw)
        let lower = trimmed.lowercased()
        guard lower.hasPrefix("type ") else { return nil }
        let payloadRaw = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !payloadRaw.isEmpty else { return nil }

        // Reject prose instructions like "type your password into the login box".
        let payloadLower = payloadRaw.lowercased()
        let isQuoted = (payloadRaw.hasPrefix("\"") && payloadRaw.hasSuffix("\"") && payloadRaw.count >= 2)
            || (payloadRaw.hasPrefix("'") && payloadRaw.hasSuffix("'") && payloadRaw.count >= 2)
        let text: String
        if isQuoted {
            text = String(payloadRaw.dropFirst().dropLast())
        } else {
            if payloadLower.contains(" into ") || payloadLower.contains(" and press ") || payloadLower.contains(" and hit ") {
                return nil
            }
            text = payloadRaw
        }
        guard !text.isEmpty, text.count <= StepLimits.text else { return nil }
        guard !text.unicodeScalars.contains(where: { $0.value < 0x20 }) else { return nil }
        return InstantMatch(
            command: .step(.typeText(text)),
            matchedPhrase: "type \(text)",
            score: 100,
            isExact: true
        )
    }

    private func matchMacInstantLine(raw: String, normalized: String) -> InstantMatch? {
        // Scroll: "scroll down", "scroll up", "scroll left", "scroll right"
        let scrollMap: [String: (Double, Double)] = [
            "scroll down": (0, -Self.defaultScrollDelta),
            "scroll up": (0, Self.defaultScrollDelta),
            "scroll left": (-Self.defaultScrollDelta, 0),
            "scroll right": (Self.defaultScrollDelta, 0),
        ]
        if let delta = scrollMap[normalized] {
            return InstantMatch(
                command: .step(.scroll(at: .zero, dx: delta.0, dy: delta.1)),
                matchedPhrase: normalized,
                score: 100,
                isExact: true
            )
        }

        // Key press: "press cmd t", "press command shift p", "press escape"
        if normalized.hasPrefix("press ") {
            let rest = String(normalized.dropFirst(6)).trimmingCharacters(in: .whitespaces)
            if let chord = Self.parseKeyChord(rest) {
                return InstantMatch(
                    command: .step(.key(chord)),
                    matchedPhrase: "press \(chord)",
                    score: 100,
                    isExact: true
                )
            }
            return nil
        }

        // Open app or URL: "open Safari", "open System Settings", "open https://example.com"
        let cased = Self.stripLeadingFillersPreservingCase(raw)
        if cased.lowercased().hasPrefix("open ") {
            var destination = String(cased.dropFirst(5)).trimmingCharacters(in: .whitespacesAndNewlines)
            destination = Self.stripTrailingFillersPreservingCase(destination)
            if Self.isValidOpenTarget(destination) {
                return InstantMatch(
                    command: .step(.open(destination)),
                    matchedPhrase: "open \(destination)",
                    score: 100,
                    isExact: true
                )
            }
            return nil
        }

        return nil
    }

    private static func parseKeyChord(_ phrase: String) -> String? {
        guard !phrase.isEmpty else { return nil }
        let rawTokens = phrase
            .replacingOccurrences(of: "+", with: " ")
            .split(separator: " ")
            .map(String.init)
        guard !rawTokens.isEmpty, rawTokens.count <= 5 else { return nil }

        let modifierAliases: [String: String] = [
            "cmd": "cmd", "command": "cmd",
            "ctrl": "ctrl", "control": "ctrl",
            "opt": "option", "option": "option", "alt": "option",
            "shift": "shift",
        ]
        let namedKeys: [String: String] = [
            "enter": "return", "return": "return",
            "esc": "escape", "escape": "escape",
            "tab": "tab", "space": "space", "spacebar": "space",
            "backspace": "delete", "delete": "delete",
            "up": "up", "down": "down", "left": "left", "right": "right",
            "home": "home", "end": "end", "pageup": "pageup", "pagedown": "pagedown",
            "comma": ",", "period": ".", "slash": "/", "minus": "-", "plus": "+", "equal": "=",
        ]

        var modifiers: [String] = []
        var keyToken: String?
        for token in rawTokens {
            if let mod = modifierAliases[token] {
                if !modifiers.contains(mod) { modifiers.append(mod) }
                continue
            }
            guard keyToken == nil else { return nil }
            if let named = namedKeys[token] {
                keyToken = named
            } else if token.count == 1, let scalar = token.unicodeScalars.first,
                      CharacterSet.alphanumerics.contains(scalar)
            {
                keyToken = token
            } else if token.hasPrefix("f"), let fn = Int(token.dropFirst()), (1...12).contains(fn) {
                keyToken = token
            } else {
                return nil
            }
        }
        guard let key = keyToken else { return nil }
        let chord = (modifiers + [key]).joined(separator: "+")
        guard chord.count <= StepLimits.chord else { return nil }
        return chord
    }

    private static func isValidOpenTarget(_ destination: String) -> Bool {
        guard !destination.isEmpty, destination.count <= StepLimits.text else { return false }
        if destination.unicodeScalars.contains(where: { $0.value < 0x20 }) { return false }

        let lower = destination.lowercased()
        // Explicit URLs are always valid open targets.
        if lower.hasPrefix("https://") || lower.hasPrefix("http://") {
            return !destination.contains(where: \.isWhitespace)
        }

        let words = destination.split(whereSeparator: \.isWhitespace).map { $0.lowercased() }
        guard (1...3).contains(words.count) else { return false }

        // Reject conversational noun phrases ("open the file I edited", "open a terminal").
        let forbiddenLeading: Set<String> = ["a", "an", "the", "my", "this", "that", "some", "any", "all"]
        if let first = words.first, forbiddenLeading.contains(first) { return false }

        let forbiddenAnywhere: Set<String> = [
            "and", "then", "or", "with", "from", "for", "to", "in", "on", "at", "that", "which", "where", "file", "folder",
        ]
        if words.contains(where: { forbiddenAnywhere.contains($0) }) { return false }

        return true
    }

    // MARK: Fuzzy fallback

    private func matchFuzzy(_ query: String) -> InstantMatch? {
        guard query.count >= 4 else { return nil }
        let queryWordCount = query.split(separator: " ").count
        guard queryWordCount <= 6 else { return nil }

        var bestEntry: InstantCommandEntry?
        var bestRatio: Double = 0
        var bestScore = 0
        var secondBestRatio: Double = 0

        for entry in fuzzyEntries {
            let entryWordCount = entry.phrase.split(separator: " ").count
            guard abs(queryWordCount - entryWordCount) <= 1 else { continue }
            let lengthRatio = Double(query.count) / Double(max(entry.phrase.count, 1))
            guard lengthRatio >= Self.minimumLengthRatio, lengthRatio <= 1.0 else { continue }
            guard let matched = FuzzyMatcher.match(query, in: entry.phrase) else { continue }
            let ratio = Double(matched.score) / Double(entry.selfScore)
            guard ratio >= Self.minimumScoreRatio else { continue }

            if ratio > bestRatio {
                if let currentBest = bestEntry, currentBest.command != entry.command {
                    secondBestRatio = max(secondBestRatio, bestRatio)
                }
                bestEntry = entry
                bestRatio = ratio
                bestScore = matched.score
            } else if let currentBest = bestEntry, currentBest.command != entry.command {
                secondBestRatio = max(secondBestRatio, ratio)
            }
        }

        guard let winner = bestEntry else { return nil }
        if secondBestRatio > 0 && (bestRatio - secondBestRatio) < Self.minimumTieMargin {
            return nil
        }
        return InstantMatch(
            command: winner.command,
            matchedPhrase: winner.phrase,
            score: bestScore,
            isExact: false
        )
    }

    // MARK: Normalization and guard rails

    private static let leadingFillers: [String] = [
        "hey davinci",
        "ok davinci",
        "okay davinci",
        "davinci",
        "can you please",
        "could you please",
        "would you please",
        "will you please",
        "can you",
        "could you",
        "would you",
        "will you",
        "go ahead and",
        "i would like to",
        "i want to",
        "please",
        "just",
        "hey",
    ]

    private static let trailingFillers: [String] = [
        "right now",
        "for me",
        "thank you",
        "thanks",
        "please",
        "now",
    ]

    private static let questionPrefixes: [String] = [
        "why ", "what ", "how ", "where ", "who ", "when ", "which ",
        "explain ", "summarize ", "summarise ", "debug ", "fix ",
        "write ", "refactor ", "tell me ", "help me ", "is there ",
        "are there ", "check if ", "check whether ", "do i have ",
        "does ", "did ",
    ]

    private static func basicNormalize(_ raw: String) -> String {
        let folded = raw
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "\u{2026}", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "+", with: " ")

        var cleaned = ""
        cleaned.reserveCapacity(folded.count)
        for scalar in folded.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) || CharacterSet.whitespacesAndNewlines.contains(scalar) {
                cleaned.unicodeScalars.append(scalar)
            } else if scalar == "'" || scalar == "\u{2019}" {
                // Drop apostrophes ("don't" -> "dont", "let's" -> "lets").
                continue
            } else {
                cleaned.append(" ")
            }
        }
        return cleaned
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    private static func stripFillersFromNormalized(_ input: String) -> String {
        var text = input
        var changed = true
        while changed {
            changed = false
            for prefix in leadingFillers {
                if text == prefix {
                    text = ""
                    changed = true
                    break
                }
                if text.hasPrefix(prefix + " ") {
                    text = String(text.dropFirst(prefix.count + 1))
                    changed = true
                    break
                }
            }
            for suffix in trailingFillers {
                if text.hasSuffix(" " + suffix) {
                    text = String(text.dropLast(suffix.count + 1))
                    changed = true
                    break
                }
            }
        }
        return text.trimmingCharacters(in: .whitespaces)
    }

    private static func stripLeadingFillersPreservingCase(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var changed = true
        while changed {
            changed = false
            let lower = text.lowercased()
            for prefix in leadingFillers {
                if lower.hasPrefix(prefix + " ") {
                    let dropCount = prefix.count + 1
                    text = String(text.dropFirst(dropCount)).trimmingCharacters(in: .whitespaces)
                    if text.hasPrefix(",") || text.hasPrefix(":") {
                        text = String(text.dropFirst()).trimmingCharacters(in: .whitespaces)
                    }
                    changed = true
                    break
                }
            }
        }
        return text
    }

    private static func stripTrailingFillersPreservingCase(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = text.last, ".!?".contains(last) {
            text.removeLast()
        }
        var changed = true
        while changed {
            changed = false
            let lower = text.lowercased()
            for suffix in trailingFillers {
                if lower.hasSuffix(" " + suffix) {
                    text = String(text.dropLast(suffix.count + 1)).trimmingCharacters(in: .whitespaces)
                    changed = true
                    break
                }
            }
        }
        return text
    }

    private static func looksLikeBrainRequest(_ normalized: String) -> Bool {
        if normalized.contains(" and ") || normalized.contains(" then ") {
            return true
        }
        for prefix in questionPrefixes {
            if normalized.hasPrefix(prefix) {
                return true
            }
        }
        if normalized.split(separator: " ").count > 8 {
            return true
        }
        return false
    }
}
