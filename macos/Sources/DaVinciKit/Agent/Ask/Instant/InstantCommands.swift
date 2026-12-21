import AppKit
import CoreGraphics
import Foundation

/// The instant surface commands an Ask request can run through `AskSurfaces`.
public enum InstantSurfaceAction: Equatable, Sendable {
    case bigger
    case smaller
    case close
    case pin
    case copy
    case insert
    case color(String)
    case moveLeft
    case moveRight
    case moveUp
    case moveDown
    case clearEverything
}

/// What an instant request runs. Everything here is derived from the action
/// catalog and the config schema, never from a hand-written list.
public enum InstantRun: Equatable, Sendable {
    case action(ShortcutAction)
    case config(key: String, value: JSONValue)
    case surface(InstantSurfaceAction)
    case mac(Step)
    case scroll(dx: Double, dy: Double)
}

public struct InstantMatch: Equatable, Sendable {
    public let run: InstantRun
    public let phrase: String

    public init(run: InstantRun, phrase: String) {
        self.run = run
        self.phrase = phrase
    }
}

/// Normalization shared by the instant matcher and the speculative-turn
/// comparison.
public enum InstantNormalizer {
    private static let leadingFillers: [[String]] = [
        ["hey", "davinci"], ["ask", "davinci"], ["can", "you"], ["could", "you"],
        ["would", "you"], ["will", "you"], ["hey"], ["please"], ["pls"], ["kindly"],
        ["just"], ["davinci"],
    ]
    private static let trailingFillers: [[String]] = [
        ["please"], ["pls"], ["now"], ["for", "me"], ["thanks"], ["thank", "you"],
    ]

    public static func tokens(_ text: String) -> [String] {
        let folded = text
            .folding(
                options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                locale: Locale(identifier: "en_US_POSIX")
            )
            .lowercased()
        var cleaned = ""
        for character in folded {
            if character.isLetter || character.isNumber {
                cleaned.append(character)
            } else {
                cleaned.append(" ")
            }
        }
        var words = cleaned.split(separator: " ").map(String.init)
        var changed = true
        while changed {
            changed = false
            for filler in leadingFillers where !filler.isEmpty {
                if words.count > filler.count, Array(words.prefix(filler.count)) == filler {
                    words.removeFirst(filler.count)
                    changed = true
                    break
                }
            }
            for filler in trailingFillers where !filler.isEmpty {
                if changed { break }
                if words.count > filler.count, Array(words.suffix(filler.count)) == filler {
                    words.removeLast(filler.count)
                    changed = true
                    break
                }
            }
        }
        return words
    }

    public static func normalize(_ text: String) -> String {
        tokens(text).joined(separator: " ")
    }
}

/// One phrase table entry with the run it triggers.
public struct InstantEntry: Sendable {
    public let phrase: String
    public let run: InstantRun

    public init(phrase: String, run: InstantRun) {
        self.phrase = phrase
        self.run = run
    }
}

/// The instant command table, generated at launch from the action catalog,
/// the config schema and the system colour names.
public struct InstantCommandTable: Sendable {
    public static let macScrollFraction = 0.25

    public let entries: [InstantEntry]
    private let exact: [String: InstantRun]
    private let fuzzy: [(phrase: String, tokens: [String], run: InstantRun, exactScore: Int)]

    public init(
        colorNames: [String],
        actions: [ShortcutAction] = ShortcutAction.allCases,
        schema: [ConfigSchemaEntry] = ConfigSchema.entries
    ) {
        var table: [String: InstantRun] = [:]
        var ordered: [InstantEntry] = []

        func add(_ raw: String, _ run: InstantRun, override: Bool = false) {
            let phrase = InstantNormalizer.normalize(raw)
            guard !phrase.isEmpty else { return }
            if !override, table[phrase] != nil { return }
            table[phrase] = run
            ordered.append(InstantEntry(phrase: phrase, run: run))
        }

        // Actions.
        for action in actions {
            for phrase in Self.actionPhrases(action) {
                add(phrase, .action(action))
            }
        }

        // Config schema values and toggles.
        for entry in schema {
            for (phrase, value) in Self.configPhrases(entry, colorNames: colorNames) {
                add(phrase, .config(key: entry.key, value: value))
            }
        }
        for (phrase, run) in Self.askDefaultPhrases(colorNames: colorNames) {
            add(phrase, run, override: true)
        }

        // Surface commands.
        for (phrase, action) in Self.surfacePhrases(colorNames: colorNames) {
            add(phrase, .surface(action), override: true)
        }

        // Mac grammar lines.
        for phrase in ["scroll down", "scroll up", "scroll left", "scroll right"] {
            let run: InstantRun
            switch phrase {
            case "scroll down": run = .scroll(dx: 0, dy: Self.macScrollFraction)
            case "scroll up": run = .scroll(dx: 0, dy: -Self.macScrollFraction)
            case "scroll left": run = .scroll(dx: -Self.macScrollFraction, dy: 0)
            default: run = .scroll(dx: Self.macScrollFraction, dy: 0)
            }
            add(phrase, run, override: true)
        }

        self.exact = table
        self.entries = ordered
        self.fuzzy = ordered.compactMap { entry in
            let tokens = entry.phrase.split(separator: " ").map(String.init)
            let score = FuzzyMatcher.match(entry.phrase, in: entry.phrase)?.score ?? 0
            return (entry.phrase, tokens, entry.run, score)
        }
    }

    public func match(_ text: String) -> InstantMatch? {
        let normalized = InstantNormalizer.normalize(text)
        guard !normalized.isEmpty else { return nil }
        if let run = exact[normalized] {
            return InstantMatch(run: run, phrase: normalized)
        }
        if let mac = Self.macLine(normalized, original: text) {
            return InstantMatch(run: mac, phrase: normalized)
        }
        let tokens = normalized.split(separator: " ").map(String.init)
        guard let first = tokens.first else { return nil }
        var best: (score: Int, entry: (phrase: String, tokens: [String], run: InstantRun, exactScore: Int))?
        let maxLengthDelta = 2
        for entry in fuzzy {
            guard entry.tokens.count == tokens.count, entry.tokens.first == first else { continue }
            let length = entry.phrase.count
            guard abs(length - normalized.count) <= maxLengthDelta else { continue }
            guard let match = FuzzyMatcher.match(normalized, in: entry.phrase) else { continue }
            guard match.score >= entry.exactScore - Self.fuzzyMargin else { continue }
            if best == nil || match.score > best!.score {
                best = (match.score, entry)
            }
        }
        if let best {
            return InstantMatch(run: best.entry.run, phrase: best.entry.phrase)
        }
        return nil
    }

    private static let fuzzyMargin = 60

    // MARK: Action phrases

    private static func actionPhrases(_ action: ShortcutAction) -> [String] {
        let title = InstantNormalizer.normalize(action.title)
        var phrases = [title]
        let lower = action.title.lowercased()

        if action.group == .settings || action == .settings {
            if action == .settings {
                phrases.append("open settings")
                phrases.append("open settings window")
            } else if action != .agentsSettings {
                phrases.append("open settings \(title)")
                phrases.append("\(title) settings")
                phrases.append("settings \(title)")
            } else {
                phrases.append("open agents settings")
                phrases.append("agents settings")
            }
        }

        switch action {
        case .splitRight, .splitDown, .splitLeft, .splitUp:
            let side = String(title.dropFirst("split ".count))
            phrases.append("split this \(side)")
            phrases.append("split the pane \(side)")
        case .closePane:
            phrases.append("close this pane")
            phrases.append("close pane")
        case .closeSession:
            phrases.append("close tab")
            phrases.append("close this tab")
        case .newTab:
            phrases.append("new tab")
            phrases.append("open a new session")
        case .nextTab:
            phrases.append("next tab")
        case .previousTab:
            phrases.append("previous tab")
        case .zoomPane:
            phrases.append("zoom this pane")
            phrases.append("maximize pane")
        case .toggleFullScreen:
            phrases.append("full screen")
            phrases.append("enter full screen")
            phrases.append("exit full screen")
        case .increaseFontSize:
            phrases.append(contentsOf: [
                "bigger font", "font bigger", "zoom in text", "bigger text",
                "larger font", "larger text", "make the font bigger",
                "make font bigger", "font size up", "increase text size",
                "zoom in font",
            ])
        case .decreaseFontSize:
            phrases.append(contentsOf: [
                "smaller font", "font smaller", "zoom out text", "smaller text",
                "make the font smaller", "make font smaller", "font size down",
                "decrease text size", "zoom out font",
            ])
        case .resetFontSize:
            phrases.append(contentsOf: [
                "reset font size", "normal font size", "default font size",
                "font size normal", "font size reset",
            ])
        case .focusLeft:
            phrases.append(contentsOf: ["focus left", "focus this left", "focus the pane left"])
        case .focusRight:
            phrases.append(contentsOf: ["focus right", "focus this right", "focus the pane right"])
        case .focusUp:
            phrases.append(contentsOf: ["focus up", "focus above", "focus this up", "focus the pane above"])
        case .focusDown:
            phrases.append(contentsOf: ["focus down", "focus below", "focus this down", "focus the pane below"])
        case .resizeLeft:
            phrases.append(contentsOf: ["resize left", "resize this left", "resize the pane left"])
        case .resizeRight:
            phrases.append(contentsOf: ["resize right", "resize this right", "resize the pane right"])
        case .resizeUp:
            phrases.append(contentsOf: ["resize up", "move divider up"])
        case .resizeDown:
            phrases.append(contentsOf: ["resize down", "move divider down"])
        case .toggleGlassPanes:
            phrases.append(contentsOf: [
                "glass panes", "turn on glass panes", "enable glass panes",
                "glass panes on", "glass panes off", "turn off glass panes",
                "disable glass panes", "toggle glass panes",
            ])
        case .toggleDimInactivePanes:
            phrases.append(contentsOf: [
                "turn on dim inactive panes", "dim inactive panes on",
                "turn off dim inactive panes", "dim inactive panes off",
                "toggle dim inactive panes",
            ])
        case .togglePaneHeaderControls:
            phrases.append(contentsOf: [
                "turn on pane header controls", "show pane header controls",
                "pane header controls on", "turn off pane header controls",
                "hide pane header controls", "pane header controls off",
                "always show pane header controls",
            ])
        case .scrollToTop:
            phrases.append(contentsOf: ["go to top", "scroll top", "top of scrollback"])
        case .scrollToBottom:
            phrases.append(contentsOf: ["go to bottom", "scroll bottom", "live output"])
        case .scrollPageUp:
            phrases.append(contentsOf: ["page up", "scroll page up"])
        case .scrollPageDown:
            phrases.append(contentsOf: ["page down", "scroll page down"])
        case .commandPalette:
            phrases.append(contentsOf: ["palette", "open palette", "open command palette"])
        case .ask:
            phrases.append(contentsOf: ["ask", "open ask", "ask davinci"])
        case .quit:
            phrases.append("quit")
        case .showMainWindow:
            phrases.append("show window")
        case .hide:
            phrases.append("hide")
        case .hideOthers:
            phrases.append("hide other apps")
        case .about:
            phrases.append("about")
        case .checkForUpdates:
            phrases.append("check for updates")
        case .help:
            phrases.append("help")
        case .keyboardShortcuts:
            phrases.append("shortcuts")
        case .diagnostics:
            phrases.append("diagnostics")
        case .reopenClosedPane:
            phrases.append("undo close")
        case .useSelectionForFind:
            phrases.append("search selection")
        default:
            if lower.hasPrefix("split ") {
                phrases.append("split this " + lower.dropFirst("split ".count))
            }
        }
        return phrases
    }

    // MARK: Config phrases

    private static let genericLastWords: Set<String> = [
        "size", "style", "color", "colour", "blink", "weight", "height", "family",
        "thickness", "amount", "mode", "enabled", "onboarded", "endpoint", "badge",
        "sound", "volume", "position", "socket", "name", "speed", "save",
    ]

    private static func camelWords(_ text: String) -> [String] {
        var words: [String] = []
        var current = ""
        for character in text {
            if character == "-" || character == "_" || character == "." {
                if !current.isEmpty { words.append(current); current = "" }
                continue
            }
            if character.isUppercase, !current.isEmpty {
                words.append(current)
                current = String(character).lowercased()
                continue
            }
            current.append(Character(character.lowercased()))
        }
        if !current.isEmpty { words.append(current) }
        return words
    }

    private static func fullKeyWords(_ key: String) -> String {
        key.split(separator: ".").flatMap { camelWords(String($0)) }.joined(separator: " ")
    }

    private static func schemaNoun(_ key: String) -> String {
        let parts = key.split(separator: ".").map(String.init)
        guard let last = parts.last else { return key }
        let lastWords = camelWords(last).joined(separator: " ")
        if parts.count >= 2, genericLastWords.contains(last) || camelWords(last).count == 1 && last == last.lowercased() && hasGenericPrefix(last) {
            let parent = camelWords(parts[parts.count - 2]).joined(separator: " ")
            return "\(parent) \(lastWords)"
        }
        return lastWords
    }

    private static func hasGenericPrefix(_ word: String) -> Bool {
        // A short title-case word such as "save" or "size" names a quality of
        // its parent key; the two words together read as the setting.
        word == "save" || word == "name"
    }

    private static func configPhrases(
        _ entry: ConfigSchemaEntry,
        colorNames: [String]
    ) -> [(String, JSONValue)] {
        var phrases: [(String, JSONValue)] = []
        let noun = schemaNoun(entry.key)
        switch entry.type {
        case .bool:
            let onOff = ["on", "off"]
            for (index, suffix) in onOff.enumerated() {
                let value = JSONValue.bool(index == 0)
                phrases.append(("\(noun) \(suffix)", value))
                phrases.append(("turn \(suffix) \(noun)", value))
            }
            phrases.append(("enable \(noun)", .bool(true)))
            phrases.append(("disable \(noun)", .bool(false)))
        case .enumeration:
            let full = fullKeyWords(entry.key)
            for value in entry.values ?? [] {
                let text = InstantNormalizer.normalize(value)
                phrases.append(("\(text) \(noun)", .string(value)))
                phrases.append(("\(noun) \(text)", .string(value)))
                phrases.append(("\(full) \(text)", .string(value)))
                phrases.append(("\(text) \(full)", .string(value)))
                phrases.append(("switch to \(text) \(noun)", .string(value)))
                phrases.append(("set \(noun) to \(text)", .string(value)))
            }
        case .string:
            if entry.key == "ask.companion.color" || entry.key.hasSuffix(".color") {
                for name in colorNames where !name.isEmpty {
                    phrases.append(("make your pointer \(name)", .string(name)))
                    phrases.append(("make the pointer \(name)", .string(name)))
                    phrases.append(("pointer \(name)", .string(name)))
                    phrases.append(("pointer colour \(name)", .string(name)))
                    phrases.append(("set pointer to \(name)", .string(name)))
                }
            }
            if entry.key == "ask.companion.speed" {
                for name in ["fast", "normal", "off"] {
                    phrases.append(("companion \(name)", .string(name)))
                    phrases.append(("companion speed \(name)", .string(name)))
                    phrases.append(("pointer \(name)", .string(name)))
                }
            }
        default:
            break
        }
        return phrases
    }

    private static func askDefaultPhrases(
        colorNames: [String]
    ) -> [(String, InstantRun)] {
        var result: [(String, InstantRun)] = []
        let large = JSONValue.string("large")
        let small = JSONValue.string("small")
        for phrase in [
            "always show answers bigger", "show answers bigger", "make answers bigger",
            "answers bigger", "bigger answers", "make answers larger", "show answers larger",
            "larger answers", "bigger answer text", "larger answer text",
        ] {
            result.append((phrase, .config(key: "ask.answer.textSize", value: large)))
        }
        for phrase in [
            "always show answers smaller", "show answers smaller", "make answers smaller",
            "answers smaller", "smaller answers", "smaller answer text",
        ] {
            result.append((phrase, .config(key: "ask.answer.textSize", value: small)))
        }
        for name in colorNames where !name.isEmpty {
            result.append(("make your pointer \(name)", .config(key: "ask.companion.color", value: .string(name))))
            result.append(("make the pointer \(name)", .config(key: "ask.companion.color", value: .string(name))))
        }
        return result
    }

    // MARK: Surface phrases

    private static func surfacePhrases(
        colorNames: [String]
    ) -> [(String, InstantSurfaceAction)] {
        var phrases: [(String, InstantSurfaceAction)] = [
            ("bigger", .bigger),
            ("make it bigger", .bigger),
            ("smaller", .smaller),
            ("make it smaller", .smaller),
            ("close that", .close),
            ("close it", .close),
            ("pin that", .pin),
            ("pin it", .pin),
            ("copy that", .copy),
            ("copy it", .copy),
            ("insert it", .insert),
            ("insert that", .insert),
            ("move it left", .moveLeft),
            ("move it right", .moveRight),
            ("move it up", .moveUp),
            ("move it down", .moveDown),
            ("move that left", .moveLeft),
            ("move that right", .moveRight),
            ("move that up", .moveUp),
            ("move that down", .moveDown),
            ("clear everything", .clearEverything),
            ("clear all", .clearEverything),
        ]
        for name in colorNames where !name.isEmpty {
            phrases.append(("make it \(name)", .color(name)))
            phrases.append(("make that \(name)", .color(name)))
            phrases.append(("colour it \(name)", .color(name)))
            phrases.append(("color it \(name)", .color(name)))
        }
        return phrases
    }

    // MARK: Mac grammar lines

    private static func macLine(_ normalized: String, original: String) -> InstantRun? {
        let tokens = normalized.split(separator: " ").map(String.init)
        guard let first = tokens.first else { return nil }

        if first == "open", tokens.count >= 2, tokens.count <= 4 {
            let rest = tokens.dropFirst()
            let stop: Set<String> = ["and", "then", "next", "please", "the", "to", "in"]
            if !rest.contains(where: { stop.contains($0) }) {
                let destination = originalTail(after: "open", in: original)
                if !destination.isEmpty {
                    return .mac(.open(destination))
                }
            }
        }
        if first == "type", tokens.count >= 2, tokens.count <= 5, tokens[1] != "into" {
            let text = originalTail(after: "type", in: original)
            if !text.isEmpty {
                return .mac(.typeText(text))
            }
        }
        if first == "press", tokens.count >= 2, tokens.count <= 5 {
            if let chord = chord(from: Array(tokens.dropFirst())) {
                return .mac(.key(chord))
            }
        }
        return nil
    }

    private static func originalTail(after verb: String, in text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let words = trimmed.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        guard let first = words.first, first.lowercased() == verb, words.count == 2 else { return "" }
        return String(words[1]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func chord(from words: [String]) -> String? {
        guard !words.isEmpty else { return nil }
        var parts: [String] = []
        for (index, word) in words.enumerated() {
            let isLast = index == words.count - 1
            switch word {
            case "cmd", "command": parts.append(isLast ? "cmd" : "cmd")
            case "shift": parts.append("shift")
            case "option", "opt", "alt": parts.append("option")
            case "control", "ctrl": parts.append("ctrl")
            case "return", "enter": parts.append(isLast ? "return" : word)
            case "escape", "esc": parts.append("escape")
            case "space", "spacebar": parts.append("space")
            case "tab": parts.append("tab")
            case "delete", "backspace": parts.append("delete")
            case "left", "right", "up", "down": parts.append(word)
            default:
                guard isLast, word.allSatisfy({ $0.isLetter || $0.isNumber }), word.count <= 16 else {
                    return nil
                }
                parts.append(word)
            }
        }
        guard parts.contains(where: { $0 != "cmd" && $0 != "shift" && $0 != "option" && $0 != "ctrl" }),
              let first = parts.first
        else { return nil }
        if parts.count == 1, first == "cmd" { return nil }
        return parts.joined(separator: "+")
    }
}

/// The live instant table and its applier. The table is generated at launch
/// from the action catalog, the config schema and the system colour names.
@MainActor
public enum InstantCommands {
    public static var colorNames: () -> [String] = {
        AskSurfaceRegistry.current?.colorNames ?? SurfaceColorNames.names
    }

    private static var cached: InstantCommandTable?

    /// Build the table now (called once when the agent router starts).
    public static func warm() {
        if cached == nil { rebuild() }
    }

    public static func rebuild() {
        cached = InstantCommandTable(colorNames: colorNames())
    }

    public static var table: InstantCommandTable {
        if let cached { return cached }
        let built = InstantCommandTable(colorNames: colorNames())
        cached = built
        return built
    }

    public static func match(_ text: String) -> InstantMatch? {
        table.match(text)
    }

    /// Runs an action or config instant command through the consent gate and
    /// the app router, exactly as an MCP caller would.
    public static func apply(
        _ run: InstantRun,
        router: AgentRouter = .shared,
        context: AgentCallContext = AgentCallContext(clientKind: "ask", agentName: "Ask")
    ) async -> Bool {
        switch run {
        case .action(let action):
            let params: JSONValue = .object(["action": .string(action.rawValue)])
            if let refusal = await AgentConsentGate.shared.refusal(
                method: "actions.invoke",
                params: params,
                context: context
            ) {
                _ = refusal
                return false
            }
            switch await router.handle(method: "actions.invoke", params: params, context: context) {
            case .success(let value):
                return value["ran"]?.boolValue ?? true
            case .failure:
                return false
            }
        case .config(let key, let value):
            let params: JSONValue = .object(["key": .string(key), "value": value])
            if let refusal = await AgentConsentGate.shared.refusal(
                method: "config.set",
                params: params,
                context: context
            ) {
                _ = refusal
                return false
            }
            switch await router.handle(method: "config.set", params: params, context: context) {
            case .success(let value):
                return value["applied"]?.boolValue ?? true
            case .failure:
                return false
            }
        default:
            return false
        }
    }

    /// Runs a surface instant command against the card or mark under the
    /// pointer, else the newest one.
    public static func applySurface(
        _ action: InstantSurfaceAction,
        surfaces: (any AskSurfaces)? = nil
    ) -> Bool {
        let owner = surfaces ?? AskSurfaceRegistry.current ?? AnswersAndMarksController.shared
        if case .clearEverything = action {
            owner.clear()
            return true
        }
        guard let id = owner.surfaceUnderPointer() ?? owner.newest() else { return false }
        switch action {
        case .clearEverything:
            return true
        case .bigger, .smaller:
            guard let controller = owner as? AnswersAndMarksController else { return false }
            let order = ["small", "regular", "large", "xlarge"]
            let current = controller.currentSizeName(forID: id) ?? "regular"
            let index = order.firstIndex(of: current) ?? 1
            let next = action == .bigger
                ? min(index + 1, order.count - 1)
                : max(index - 1, 0)
            guard next != index else { return false }
            owner.edit(id, SurfaceChange(size: order[next]))
            return true
        case .close:
            owner.erase(id)
            return true
        case .pin:
            guard let controller = owner as? AnswersAndMarksController else { return false }
            controller.pin(id)
            return true
        case .copy:
            guard let controller = owner as? AnswersAndMarksController,
                  let text = controller.answerText(forID: id)
            else { return false }
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            return true
        case .insert:
            guard let controller = owner as? AnswersAndMarksController,
                  let text = controller.answerText(forID: id)
            else { return false }
            return controller.insert(text)
        case .color(let name):
            guard owner.colorNames.contains(name) else { return false }
            owner.edit(id, SurfaceChange(color: name))
            return true
        case .moveLeft, .moveRight, .moveUp, .moveDown:
            guard let controller = owner as? AnswersAndMarksController,
                  let info = controller.list().first(where: { $0.id == id })
            else { return false }
            let step = DesignTokens.Space.l
            var center = CGPoint(x: info.frame.midX, y: info.frame.midY)
            switch action {
            case .moveLeft: center.x -= step
            case .moveRight: center.x += step
            case .moveUp: center.y += step
            case .moveDown: center.y -= step
            default: break
            }
            controller.move(id, .point(center))
            return true
        }
    }
}
