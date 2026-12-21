import CoreGraphics
import Foundation

/// A target named in a step: an Accessibility element `#N` or a frame point.
public enum StepTarget: Equatable, Sendable {
    case element(Int)
    case point(CGPoint)
}

/// Where a `run` step opens its pane.
public enum StepSplit: String, Equatable, Sendable {
    case right
    case down
    case tab
}

/// One line in the step grammar (docs/agents.md#steps). P21.1 owns the
/// parser, the gate and the show verbs; the other tasks execute these cases.
public enum Step: Equatable, Sendable {
    // daVinci
    case doAction(id: String, pane: String?)
    case set(key: String, value: String)
    case run(command: String, split: StepSplit?)
    case send(pane: String, text: String)
    case read(pane: String)

    // Apps
    case open(String)
    case press(element: Int)
    case focus(element: Int)
    case typeInto(element: Int, text: String)
    case click(CGPoint)
    case doubleClick(CGPoint)
    case rightClick(CGPoint)
    case drag(from: CGPoint, to: CGPoint)
    case scroll(at: CGPoint, dx: Double, dy: Double)
    case key(String)
    case typeText(String)
    case wait(milliseconds: Int)
    case holdMouse
    case releaseMouse
    case movePointer(CGPoint)

    // Show and talk
    case say(String)
    case answer(text: String, anchor: SurfaceAnchor)
    case point(target: StepTarget, label: String?)
    case circle(target: StepTarget, radius: Double)
    case highlight(target: StepTarget, size: CGSize)
    case box(target: StepTarget, size: CGSize?, label: String?)
    case arrow(from: StepTarget, to: StepTarget?, label: String?)
    case step(number: Int, target: StepTarget, label: String?)
    case note(target: StepTarget?, text: String)
    case edit(id: String, change: SurfaceChange)
    case move(id: String, anchor: SurfaceAnchor)
    case pin(id: String)
    case erase(id: String)
    case clear
    case ask(String)
    case done(String)
}

/// A rejected step line with the rule it broke. `StepParser` records the
/// reason for every malformed known verb; prose with no verb is ignored.
public struct StepParseError: Error, Equatable, Sendable {
    public let reason: String

    public init(reason: String) {
        self.reason = reason
    }
}

/// Names of the system colours a show step may ask for. The parser checks the
/// name without AppKit; P21.7 maps each to its semantic `NSColor`.
public enum SurfaceColorNames {
    public static let accent = "accent"
    public static let names: [String] = [
        accent, "red", "orange", "yellow", "green", "mint", "teal", "cyan",
        "blue", "indigo", "purple", "pink", "brown", "gray",
    ]
}

/// Limits shared by the parser and the gate.
public enum StepLimits {
    public static let text = 2000
    public static let answerText = 4000
    public static let shortText = 200
    public static let label = 120
    public static let waitMilliseconds = 10_000
    public static let id = 64
    public static let chord = 64
    public static let pane = 128
    public static let action = 128
    public static let stepNumber = 9999
}

/// An incremental parser: feed chunks of model text in, get each complete
/// step line out as soon as it ends.
public struct StepParser: Sendable {
    public private(set) var rejections: [String] = []
    private var buffer = ""
    private let frame: CGRect?
    private let elementIndices: Set<Int>?

    public init(frame: CGRect? = nil, elementIndices: Set<Int>? = nil) {
        self.frame = frame
        self.elementIndices = elementIndices
    }

    public mutating func feed(_ text: String) -> [Step] {
        buffer += text
        var steps: [Step] = []
        while let newline = buffer.firstIndex(of: "\n") {
            var line = String(buffer[..<newline])
            buffer.removeSubrange(...newline)
            if line.hasSuffix("\r") { line.removeLast() }
            appendStep(from: line, into: &steps)
        }
        return steps
    }

    public mutating func finish() -> [Step] {
        var steps: [Step] = []
        let remaining = buffer
        buffer = ""
        if !remaining.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            appendStep(from: remaining, into: &steps)
        }
        return steps
    }

    public mutating func reset() {
        buffer = ""
        rejections = []
    }

    private mutating func appendStep(from line: String, into steps: inout [Step]) {
        switch StepParser.parseDetailed(line, frame: frame, elementIndices: elementIndices) {
        case .success(let step?):
            steps.append(step)
        case .success(nil):
            break
        case .failure(let error):
            rejections.append(error.reason)
        }
    }

    public static func parse(_ line: String) -> Step? {
        parse(line, frame: nil, elementIndices: nil)
    }

    public static func parse(
        _ line: String,
        frame: CGRect?,
        elementIndices: Set<Int>? = nil
    ) -> Step? {
        switch parseDetailed(line, frame: frame, elementIndices: elementIndices) {
        case .success(let step): step
        case .failure: nil
        }
    }

    /// The line parser with a reason. `.success(nil)` is an ignored line:
    /// prose with no known verb or a code fence.
    public static func parseDetailed(
        _ line: String,
        frame: CGRect? = nil,
        elementIndices: Set<Int>? = nil
    ) -> Result<Step?, StepParseError> {
        do {
            return .success(try builder(frame: frame, indices: elementIndices).parse(line))
        } catch let error as StepParseError {
            return .failure(error)
        } catch {
            return .failure(StepParseError(reason: "could not parse the line"))
        }
    }

    private struct Builder {
        let frame: CGRect?
        let indices: Set<Int>?

        func parse(_ rawLine: String) throws -> Step? {
            let line = stripFormatting(rawLine)
            if line.isEmpty { return nil }
            let tokens = try tokenize(line)
            guard let first = tokens.first else { return nil }
            let verb = first.text.lowercased()
            guard Self.verbs.contains(verb) else { return nil }
            var rest = Array(tokens.dropFirst())

            if Self.showVerbs.contains(verb) && verb != "edit" && verb != "move"
                && verb != "pin" && verb != "erase"
            {
                rest = try strippingSurfaceID(rest, required: false)
            }

            switch verb {
            case "do": return try parseDo(rest)
            case "set": return try parseSet(rest)
            case "run": return try parseRun(rest)
            case "send": return try parseSend(rest)
            case "read": return try parseRead(rest)
            case "open": return try parseOpen(rest)
            case "press": return try parseElementOnly(rest, name: "press", make: Step.press)
            case "focus": return try parseElementOnly(rest, name: "focus", make: Step.focus)
            case "type": return try parseType(rest)
            case "click": return .click(try parsePointOnly(rest, name: "click"))
            case "double": return .doubleClick(try parsePointOnly(rest, name: "double"))
            case "right": return .rightClick(try parsePointOnly(rest, name: "right"))
            case "drag": return try parseDrag(rest)
            case "scroll": return try parseScroll(rest)
            case "key": return try parseKey(rest)
            case "wait": return try parseWait(rest)
            case "hold": return try parseHold(rest, release: false)
            case "release": return try parseHold(rest, release: true)
            case "move":
                if rest.first?.quoted == false, rest.first?.text.hasPrefix("@") == true {
                    return try parseSurfaceMove(rest)
                }
                return .movePointer(try parsePointOnly(rest, name: "move"))
            case "say": return try parseSay(rest)
            case "answer": return try parseAnswer(rest)
            case "point": return try parsePointMark(rest)
            case "circle": return try parseCircle(rest)
            case "highlight": return try parseHighlight(rest)
            case "box": return try parseBox(rest)
            case "arrow": return try parseArrow(rest)
            case "step": return try parseStepMark(rest)
            case "note": return try parseNote(rest)
            case "edit": return try parseEdit(rest)
            case "pin": return try parseIDOnly(rest, name: "pin", make: Step.pin)
            case "erase": return try parseIDOnly(rest, name: "erase", make: Step.erase)
            case "clear": return try parseClear(rest)
            case "ask": return try parseShortTalk(rest, name: "ask", make: Step.ask)
            case "done": return try parseShortTalk(rest, name: "done", make: Step.done)
            default: return nil
            }
        }

        private static let verbs: Set<String> = [
            "do", "set", "run", "send", "read", "open", "press", "focus", "type",
            "click", "double", "right", "drag", "scroll", "key", "wait", "hold",
            "release", "move", "say", "answer", "point", "circle", "highlight",
            "box", "arrow", "step", "note", "edit", "pin", "erase", "clear",
            "ask", "done",
        ]

        private static let showVerbs: Set<String> = [
            "say", "answer", "point", "circle", "highlight", "box", "arrow",
            "step", "note", "edit", "move", "pin", "erase", "clear",
        ]

        // MARK: Line cleaning and tokens

        private func stripFormatting(_ raw: String) -> String {
            var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if s.isEmpty { return "" }
            // Fence lines carry no step; a one-line code span wrapped in
            // backticks keeps its content.
            if s.hasPrefix("```") || s.hasPrefix("~~~") {
                if s.count > 6, s.hasSuffix("```") || s.hasSuffix("~~~") {
                    s = String(s.dropFirst(3).dropLast(3))
                        .trimmingCharacters(in: .whitespaces)
                } else {
                    return ""
                }
            }
            // Markdown bullet, blockquote and ordered-list prefixes.
            if s.hasPrefix("- [ ] ") || s.hasPrefix("- [x] ") || s.hasPrefix("- [X] ") {
                s = String(s.dropFirst(6))
            } else if s.hasPrefix("> ") {
                s = String(s.dropFirst(2))
            }
            while let first = s.first, "-*+•".contains(first) {
                let rest = s.dropFirst()
                guard rest.first == " " || rest.first == "\t" else { break }
                s = String(rest.drop(while: { $0 == " " || $0 == "\t" }))
            }
            if let range = s.range(of: #"^\d+[.)]\s+"#, options: .regularExpression) {
                s.removeSubrange(range)
            } else if let range = s.range(of: #"^\d+:\s+"#, options: .regularExpression) {
                s.removeSubrange(range)
            }
            s = s.replacingOccurrences(of: "“", with: "\"")
                .replacingOccurrences(of: "”", with: "\"")
                .replacingOccurrences(of: "‘", with: "'")
                .replacingOccurrences(of: "’", with: "'")
            return s.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        private func tokenize(_ line: String) throws -> [Token] {
            var tokens: [Token] = []
            var i = line.startIndex
            while i < line.endIndex {
                let c = line[i]
                if c.isWhitespace || c == "," || c == "(" || c == ")" || c == "`" {
                    i = line.index(after: i)
                    continue
                }
                if c == "\"" || c == "'" {
                    let quote = c
                    i = line.index(after: i)
                    var value = ""
                    var closed = false
                    while i < line.endIndex {
                        let ch = line[i]
                        if ch == "\\" {
                            let next = line.index(after: i)
                            guard next < line.endIndex else {
                                throw StepParseError(reason: "unterminated escape in string")
                            }
                            let escaped = line[next]
                            switch escaped {
                            case "n": value.append("\n")
                            case "t": value.append("\t")
                            case "r": value.append("\r")
                            case "\"": value.append("\"")
                            case "'": value.append("'")
                            case "\\": value.append("\\")
                            default: value.append(escaped)
                            }
                            i = line.index(after: next)
                            continue
                        }
                        if ch == quote {
                            closed = true
                            i = line.index(after: i)
                            break
                        }
                        value.append(ch)
                        i = line.index(after: i)
                    }
                    guard closed else {
                        throw StepParseError(reason: "unterminated quoted string")
                    }
                    tokens.append(Token(text: value, quoted: true))
                    continue
                }
                var word = ""
                while i < line.endIndex {
                    let ch = line[i]
                    if ch.isWhitespace || ch == "," || ch == "(" || ch == ")" || ch == "`" {
                        break
                    }
                    word.append(ch)
                    i = line.index(after: i)
                }
                if !word.isEmpty {
                    tokens.append(Token(text: word, quoted: false))
                }
            }
            return tokens
        }

        // MARK: Shared checks

        private func requireCount(_ tokens: [Token], _ count: Int, _ what: String) throws {
            guard tokens.count == count else {
                throw StepParseError(reason: "\(what) expects \(count) argument\(count == 1 ? "" : "s")")
            }
        }

        private func requireNoExtra(_ tokens: [Token], _ what: String) throws {
            guard tokens.isEmpty else {
                throw StepParseError(reason: "unexpected text after \(what)")
            }
        }

        private func number(_ token: Token, what: String) throws -> Double {
            guard let value = Double(token.text), value.isFinite else {
                throw StepParseError(reason: "\(what) must be a finite number")
            }
            return value
        }

        private func integer(_ token: Token, what: String) throws -> Int {
            let value = try number(token, what: what)
            guard value == value.rounded(), abs(value) < 1_000_000_000 else {
                throw StepParseError(reason: "\(what) must be a whole number")
            }
            return Int(value)
        }

        private func point(x: Token, y: Token) throws -> CGPoint {
            let px = try number(x, what: "x")
            let py = try number(y, what: "y")
            let point = CGPoint(x: px, y: py)
            if let frame {
                let inside = px >= Double(frame.minX) && px <= Double(frame.maxX)
                    && py >= Double(frame.minY) && py <= Double(frame.maxY)
                guard inside else {
                    throw StepParseError(reason: "point (\(x.text), \(y.text)) is outside the frame")
                }
            } else {
                guard px >= 0, py >= 0 else {
                    throw StepParseError(reason: "point coordinates must not be negative")
                }
            }
            guard px >= -1_000_000, px <= 1_000_000, py >= -1_000_000, py <= 1_000_000 else {
                throw StepParseError(reason: "point coordinates are out of range")
            }
            return point
        }

        private func size(width: Token, height: Token) throws -> CGSize {
            let w = try number(width, what: "width")
            let h = try number(height, what: "height")
            guard w > 0, h > 0 else {
                throw StepParseError(reason: "width and height must be positive")
            }
            guard w <= 1_000_000, h <= 1_000_000 else {
                throw StepParseError(reason: "size is out of range")
            }
            return CGSize(width: w, height: h)
        }

        private func element(_ token: Token) throws -> Int {
            guard token.text.hasPrefix("#") else {
                throw StepParseError(reason: "expected an element like #N")
            }
            let digits = token.text.dropFirst()
            guard let index = Int(digits), index >= 1, index <= 100_000 else {
                throw StepParseError(reason: "element must be #N with N at least 1")
            }
            if let indices, !indices.contains(index) {
                throw StepParseError(reason: "element #\(index) is not in the current element table")
            }
            return index
        }

        private func string(
            _ token: Token,
            what: String,
            limit: Int,
            allowEmpty: Bool = false
        ) throws -> String {
            guard token.quoted || !token.text.isEmpty else {
                throw StepParseError(reason: "\(what) must be quoted text")
            }
            let value = token.text
            if !allowEmpty && value.isEmpty {
                throw StepParseError(reason: "\(what) must not be empty")
            }
            guard value.count <= limit else {
                throw StepParseError(reason: "\(what) is longer than \(limit) characters")
            }
            for scalar in value.unicodeScalars {
                if scalar.value < 0x20, scalar != "\n", scalar != "\t", scalar != "\r" {
                    throw StepParseError(reason: "\(what) contains a control character")
                }
            }
            return value
        }

        private func label(_ token: Token?) throws -> String? {
            guard let token else { return nil }
            guard token.quoted else {
                throw StepParseError(reason: "label must be quoted text")
            }
            let value = try string(token, what: "label", limit: StepLimits.label)
            if value.contains("\n") || value.contains("\r") {
                throw StepParseError(reason: "label must be one line")
            }
            return value
        }

        private func surfaceID(_ token: Token, what: String) throws -> String {
            guard token.text.hasPrefix("@") else {
                throw StepParseError(reason: "\(what) expects a surface id like @card")
            }
            let id = String(token.text.dropFirst())
            guard !id.isEmpty, id.count <= StepLimits.id,
                  id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" })
            else {
                throw StepParseError(reason: "surface id must be 1 to \(StepLimits.id) letters, digits, - or _")
            }
            return id
        }

        private func strippingSurfaceID(_ tokens: [Token], required: Bool) throws -> [Token] {
            var result: [Token] = []
            var found = false
            for token in tokens {
                if !token.quoted, token.text.hasPrefix("@") {
                    guard !found else {
                        throw StepParseError(reason: "only one surface id is allowed")
                    }
                    _ = try surfaceID(token, what: "surface id")
                    found = true
                    continue
                }
                result.append(token)
            }
            if required && !found {
                throw StepParseError(reason: "surface id is required")
            }
            return result
        }

        private func target(at tokens: [Token], cursor: inout Int) throws -> StepTarget {
            guard cursor < tokens.count else {
                throw StepParseError(reason: "expected a target: #N or X Y")
            }
            if !tokens[cursor].quoted, tokens[cursor].text.hasPrefix("#") {
                let index = try element(tokens[cursor])
                cursor += 1
                return .element(index)
            }
            guard cursor + 1 < tokens.count else {
                throw StepParseError(reason: "expected a point: X Y")
            }
            let p = try point(x: tokens[cursor], y: tokens[cursor + 1])
            cursor += 2
            return .point(p)
        }

        private func surfaceAnchor(at tokens: [Token], cursor: inout Int) throws -> SurfaceAnchor {
            let t = try target(at: tokens, cursor: &cursor)
            switch t {
            case .element(let index): return .element(index)
            case .point(let p): return .point(p)
            }
        }

        private func parsePointOnly(_ tokens: [Token], name: String) throws -> CGPoint {
            try requireCount(tokens, 2, name)
            return try point(x: tokens[0], y: tokens[1])
        }

        private func parseElementOnly(
            _ tokens: [Token],
            name: String,
            make: (Int) -> Step
        ) throws -> Step {
            try requireCount(tokens, 1, name)
            return make(try element(tokens[0]))
        }

        private func parseIDOnly(
            _ tokens: [Token],
            name: String,
            make: (String) -> Step
        ) throws -> Step {
            try requireCount(tokens, 1, name)
            return make(try surfaceID(tokens[0], what: name))
        }

        private func anchorText(_ anchor: SurfaceAnchor) -> String {
            switch anchor {
            case .pointer: return ""
            case .element(let index): return "#\(index)"
            case .pane(let id): return "pane \(id)"
            case .point(let p): return "\(format(p.x)) \(format(p.y))"
            case .rect(let r):
                return "\(format(r.minX)) \(format(r.minY)) \(format(r.width)) \(format(r.height))"
            case .window: return "window"
            }
        }

        private func targetText(_ target: StepTarget) -> String {
            switch target {
            case .element(let index): return "#\(index)"
            case .point(let p): return "\(format(p.x)) \(format(p.y))"
            }
        }

        private func format(_ value: Double) -> String {
            if value == value.rounded(), abs(value) < 1e15 {
                return String(Int(value))
            }
            return String(value)
        }

        // MARK: daVinci verbs

        private func parseDo(_ tokens: [Token]) throws -> Step {
            guard let first = tokens.first else {
                throw StepParseError(reason: "do expects an action id")
            }
            let id = first.text
            guard !id.isEmpty, id.count <= StepLimits.action,
                  id.allSatisfy({ $0.isLetter || $0.isNumber || "._-:".contains($0) })
            else {
                throw StepParseError(reason: "action id is not valid")
            }
            var pane: String?
            var i = 1
            while i < tokens.count {
                let t = tokens[i]
                if t.text.lowercased() == "pane" || t.text.lowercased() == "pane=" {
                    guard i + 1 < tokens.count else {
                        throw StepParseError(reason: "pane option expects a pane id")
                    }
                    pane = try paneID(tokens[i + 1])
                    i += 2
                } else if t.text.lowercased().hasPrefix("pane=") {
                    let value = String(t.text.dropFirst(5))
                    pane = try paneID(Token(text: value, quoted: t.quoted))
                    i += 1
                } else {
                    throw StepParseError(reason: "unexpected text after do")
                }
            }
            return .doAction(id: id, pane: pane)
        }

        private func paneID(_ token: Token) throws -> String {
            let value = token.text
            guard !value.isEmpty, value.count <= StepLimits.pane,
                  !value.contains(where: { $0.isWhitespace || $0.isNewline }),
                  !value.unicodeScalars.contains(where: { $0.value < 0x20 })
            else {
                throw StepParseError(reason: "pane id is not valid")
            }
            return value
        }

        private func parseSet(_ tokens: [Token]) throws -> Step {
            guard tokens.count == 2 else {
                throw StepParseError(reason: "set expects a key and one value")
            }
            let key = tokens[0].text
            guard let firstKey = key.first, firstKey.isLetter,
                  key.count <= 128,
                  key.allSatisfy({ $0.isLetter || $0.isNumber || "._-".contains($0) })
            else {
                throw StepParseError(reason: "setting key is not valid")
            }
            let value = try string(tokens[1], what: "value", limit: StepLimits.text, allowEmpty: true)
            return .set(key: key, value: value)
        }

        private func parseRun(_ tokens: [Token]) throws -> Step {
            guard let first = tokens.first else {
                throw StepParseError(reason: "run expects a command")
            }
            guard first.quoted else {
                throw StepParseError(reason: "run expects a quoted command")
            }
            let command = try string(first, what: "command", limit: StepLimits.text)
            var split: StepSplit?
            var i = 1
            while i < tokens.count {
                let t = tokens[i]
                let lower = t.text.lowercased()
                if lower == "split=" {
                    guard i + 1 < tokens.count else {
                        throw StepParseError(reason: "split option expects right, down or tab")
                    }
                    split = try splitValue(tokens[i + 1].text)
                    i += 2
                } else if lower.hasPrefix("split=") {
                    split = try splitValue(String(t.text.dropFirst(6)))
                    i += 1
                } else {
                    throw StepParseError(reason: "unexpected text after run")
                }
            }
            return .run(command: command, split: split)
        }

        private func splitValue(_ value: String) throws -> StepSplit {
            guard let split = StepSplit(rawValue: value.lowercased()) else {
                throw StepParseError(reason: "split must be right, down or tab")
            }
            return split
        }

        private func parseSend(_ tokens: [Token]) throws -> Step {
            guard tokens.count == 2 else {
                throw StepParseError(reason: "send expects a pane and quoted text")
            }
            let pane = try paneID(tokens[0])
            guard tokens[1].quoted else {
                throw StepParseError(reason: "send expects quoted text")
            }
            let text = try string(tokens[1], what: "text", limit: StepLimits.text)
            return .send(pane: pane, text: text)
        }

        private func parseRead(_ tokens: [Token]) throws -> Step {
            try requireCount(tokens, 1, "read")
            return .read(pane: try paneID(tokens[0]))
        }

        // MARK: App verbs

        private func parseOpen(_ tokens: [Token]) throws -> Step {
            try requireCount(tokens, 1, "open")
            let value = tokens[0].quoted
                ? try string(tokens[0], what: "destination", limit: StepLimits.text)
                : (tokens[0].text.isEmpty ? "" : tokens[0].text)
            guard !value.isEmpty, value.count <= StepLimits.text else {
                throw StepParseError(reason: "destination is empty or too long")
            }
            if value.unicodeScalars.contains(where: { $0.value < 0x20 }) {
                throw StepParseError(reason: "destination contains a control character")
            }
            return .open(value)
        }

        private func parseType(_ tokens: [Token]) throws -> Step {
            guard let first = tokens.first else {
                throw StepParseError(reason: "type expects text or #N \"text\"")
            }
            if !first.quoted, first.text.hasPrefix("#") {
                guard tokens.count == 2 else {
                    throw StepParseError(reason: "type #N expects quoted text")
                }
                let index = try element(first)
                guard tokens[1].quoted else {
                    throw StepParseError(reason: "type #N expects quoted text")
                }
                let text = try string(tokens[1], what: "text", limit: StepLimits.text)
                return .typeInto(element: index, text: text)
            }
            try requireCount(tokens, 1, "type")
            guard first.quoted else {
                throw StepParseError(reason: "type expects quoted text")
            }
            let text = try string(first, what: "text", limit: StepLimits.text)
            return .typeText(text)
        }

        private func parseDrag(_ tokens: [Token]) throws -> Step {
            try requireCount(tokens, 4, "drag")
            let from = try point(x: tokens[0], y: tokens[1])
            let to = try point(x: tokens[2], y: tokens[3])
            return .drag(from: from, to: to)
        }

        private func parseScroll(_ tokens: [Token]) throws -> Step {
            try requireCount(tokens, 4, "scroll")
            let at = try point(x: tokens[0], y: tokens[1])
            let dx = try number(tokens[2], what: "dx")
            let dy = try number(tokens[3], what: "dy")
            guard abs(dx) <= 1_000_000, abs(dy) <= 1_000_000 else {
                throw StepParseError(reason: "scroll amount is out of range")
            }
            return .scroll(at: at, dx: dx, dy: dy)
        }

        private func parseKey(_ tokens: [Token]) throws -> Step {
            try requireCount(tokens, 1, "key")
            let chord = tokens[0].text
            guard !chord.isEmpty, chord.count <= StepLimits.chord,
                  chord.allSatisfy({ $0.isLetter || $0.isNumber || "+-_.".contains($0) }),
                  chord.contains(where: { $0.isLetter || $0.isNumber })
            else {
                throw StepParseError(reason: "key expects a chord like cmd+q")
            }
            return .key(chord)
        }

        private func parseWait(_ tokens: [Token]) throws -> Step {
            try requireCount(tokens, 1, "wait")
            let raw = tokens[0].text.lowercased()
            var value: Double
            if raw.hasSuffix("ms") {
                value = try number(Token(text: String(raw.dropLast(2)), quoted: false), what: "wait")
            } else if raw.hasSuffix("s") {
                value = try number(Token(text: String(raw.dropLast()), quoted: false), what: "wait") * 1000
            } else {
                value = try number(tokens[0], what: "wait")
            }
            guard value.isFinite, value >= 0, value <= Double(StepLimits.waitMilliseconds) else {
                throw StepParseError(reason: "wait must be 0 to \(StepLimits.waitMilliseconds) ms")
            }
            guard value == value.rounded() else {
                throw StepParseError(reason: "wait must be a whole number of milliseconds")
            }
            return .wait(milliseconds: Int(value))
        }

        private func parseHold(_ tokens: [Token], release: Bool) throws -> Step {
            try requireCount(tokens, 1, release ? "release" : "hold")
            guard tokens[0].text.lowercased() == "mouse" else {
                throw StepParseError(reason: "expected mouse")
            }
            return release ? .releaseMouse : .holdMouse
        }

        // MARK: Show and talk

        private func parseSay(_ tokens: [Token]) throws -> Step {
            try requireCount(tokens, 1, "say")
            guard tokens[0].quoted else {
                throw StepParseError(reason: "say expects quoted text")
            }
            let text = try string(tokens[0], what: "text", limit: StepLimits.shortText)
            guard !text.contains("\n"), !text.contains("\r") else {
                throw StepParseError(reason: "say text must be one line")
            }
            return .say(text)
        }

        private func parseShortTalk(
            _ tokens: [Token],
            name: String,
            make: (String) -> Step
        ) throws -> Step {
            try requireCount(tokens, 1, name)
            guard tokens[0].quoted else {
                throw StepParseError(reason: "\(name) expects quoted text")
            }
            let text = try string(tokens[0], what: "text", limit: StepLimits.text)
            return make(text)
        }

        private func parseAnswer(_ tokens: [Token]) throws -> Step {
            var rest = tokens
            var anchor: SurfaceAnchor = .pointer
            if let first = rest.first, !first.quoted, first.text.lowercased() == "pane" {
                guard rest.count >= 3 else {
                    throw StepParseError(reason: "answer pane expects a pane id and text")
                }
                anchor = .pane(try paneID(rest[1]))
                rest.removeFirst(2)
            } else if let first = rest.first, !first.quoted, first.text.hasPrefix("#") {
                anchor = .element(try element(first))
                rest.removeFirst()
            } else if rest.count >= 3,
                      !rest[0].quoted,
                      !rest[1].quoted,
                      Double(rest[0].text) != nil,
                      Double(rest[1].text) != nil
            {
                let p = try point(x: rest[0], y: rest[1])
                anchor = .point(p)
                rest.removeFirst(2)
            }
            try requireCount(rest, 1, "answer")
            guard rest[0].quoted else {
                throw StepParseError(reason: "answer expects quoted markdown")
            }
            let text = try string(rest[0], what: "answer", limit: StepLimits.answerText)
            return .answer(text: text, anchor: anchor)
        }

        private func parsePointMark(_ tokens: [Token]) throws -> Step {
            var cursor = 0
            let t = try target(at: tokens, cursor: &cursor)
            let lbl = cursor < tokens.count ? try label(tokens[cursor]) : nil
            cursor += lbl == nil ? 0 : 1
            guard cursor == tokens.count else {
                throw StepParseError(reason: "unexpected text after point")
            }
            return .point(target: t, label: lbl)
        }

        private func parseCircle(_ tokens: [Token]) throws -> Step {
            var cursor = 0
            let t = try target(at: tokens, cursor: &cursor)
            guard cursor < tokens.count else {
                throw StepParseError(reason: "circle expects a radius")
            }
            guard cursor == tokens.count - 1 else {
                throw StepParseError(reason: "unexpected text after circle")
            }
            let r = try number(tokens[cursor], what: "radius")
            guard r > 0, r <= 1_000_000 else {
                throw StepParseError(reason: "radius must be positive")
            }
            return .circle(target: t, radius: r)
        }

        private func parseHighlight(_ tokens: [Token]) throws -> Step {
            var cursor = 0
            let t = try target(at: tokens, cursor: &cursor)
            guard cursor + 2 <= tokens.count else {
                throw StepParseError(reason: "highlight expects width and height")
            }
            let s = try size(width: tokens[cursor], height: tokens[cursor + 1])
            cursor += 2
            guard cursor == tokens.count else {
                throw StepParseError(reason: "unexpected text after highlight")
            }
            return .highlight(target: t, size: s)
        }

        private func parseBox(_ tokens: [Token]) throws -> Step {
            var cursor = 0
            let t = try target(at: tokens, cursor: &cursor)
            var boxSize: CGSize?
            if cursor + 2 <= tokens.count,
               Double(tokens[cursor].text) != nil,
               Double(tokens[cursor + 1].text) != nil
            {
                boxSize = try size(width: tokens[cursor], height: tokens[cursor + 1])
                cursor += 2
            }
            let lbl = cursor < tokens.count ? try label(tokens[cursor]) : nil
            cursor += lbl == nil ? 0 : 1
            guard cursor == tokens.count else {
                throw StepParseError(reason: "unexpected text after box")
            }
            return .box(target: t, size: boxSize, label: lbl)
        }

        private func parseArrow(_ tokens: [Token]) throws -> Step {
            var cursor = 0
            guard let first = tokens.first else {
                throw StepParseError(reason: "arrow expects coordinates or #N")
            }
            let from: StepTarget
            if !first.quoted, first.text.hasPrefix("#") {
                from = .element(try element(first))
                cursor = 1
            } else {
                guard tokens.count >= 2 else {
                    throw StepParseError(reason: "arrow expects X1 Y1")
                }
                from = .point(try point(x: tokens[0], y: tokens[1]))
                cursor = 2
            }
            var to: StepTarget?
            if cursor < tokens.count, !tokens[cursor].quoted, tokens[cursor].text.hasPrefix("#") {
                to = .element(try element(tokens[cursor]))
                cursor += 1
            } else if cursor + 1 < tokens.count,
                      !tokens[cursor].quoted,
                      !tokens[cursor + 1].quoted,
                      Double(tokens[cursor].text) != nil,
                      Double(tokens[cursor + 1].text) != nil
            {
                to = .point(try point(x: tokens[cursor], y: tokens[cursor + 1]))
                cursor += 2
            }
            let lbl = cursor < tokens.count ? try label(tokens[cursor]) : nil
            cursor += lbl == nil ? 0 : 1
            guard cursor == tokens.count else {
                throw StepParseError(reason: "unexpected text after arrow")
            }
            return .arrow(from: from, to: to, label: lbl)
        }

        private func parseStepMark(_ tokens: [Token]) throws -> Step {
            guard tokens.count >= 3 else {
                throw StepParseError(reason: "step expects K and a target")
            }
            let k = try integer(tokens[0], what: "step number")
            guard k >= 1, k <= StepLimits.stepNumber else {
                throw StepParseError(reason: "step number must be 1 to \(StepLimits.stepNumber)")
            }
            var cursor = 1
            let t = try target(at: tokens, cursor: &cursor)
            let lbl = cursor < tokens.count ? try label(tokens[cursor]) : nil
            cursor += lbl == nil ? 0 : 1
            guard cursor == tokens.count else {
                throw StepParseError(reason: "unexpected text after step")
            }
            return .step(number: k, target: t, label: lbl)
        }

        private func parseNote(_ tokens: [Token]) throws -> Step {
            var rest = tokens
            var t: StepTarget?
            if let first = rest.first, first.quoted {
                // note "text" at the pointer
            } else {
                var cursor = 0
                t = try target(at: rest, cursor: &cursor)
                rest.removeFirst(cursor)
            }
            try requireCount(rest, 1, "note")
            guard rest[0].quoted else {
                throw StepParseError(reason: "note expects quoted text")
            }
            let text = try string(rest[0], what: "note", limit: StepLimits.shortText)
            return .note(target: t, text: text)
        }

        private func parseEdit(_ tokens: [Token]) throws -> Step {
            guard let first = tokens.first else {
                throw StepParseError(reason: "edit expects a surface id")
            }
            let id = try surfaceID(first, what: "edit")
            var change = SurfaceChange()
            var i = 1
            while i < tokens.count {
                let raw = tokens[i]
                let lower = raw.text.lowercased()
                if lower.hasPrefix("size=") {
                    let v = String(raw.text.dropFirst(5)).lowercased()
                    guard ["small", "regular", "large", "xlarge"].contains(v) else {
                        throw StepParseError(reason: "size must be small, regular, large or xlarge")
                    }
                    guard change.size == nil else {
                        throw StepParseError(reason: "size is given twice")
                    }
                    change.size = v
                    i += 1
                } else if lower.hasPrefix("color=") {
                    let v = String(raw.text.dropFirst(6)).lowercased()
                    guard SurfaceColorNames.names.contains(v) else {
                        throw StepParseError(reason: "color is not a system colour name")
                    }
                    guard change.color == nil else {
                        throw StepParseError(reason: "color is given twice")
                    }
                    change.color = v
                    i += 1
                } else if lower.hasPrefix("at=") {
                    guard change.anchor == nil else {
                        throw StepParseError(reason: "at is given twice")
                    }
                    let rhs = String(raw.text.dropFirst(3))
                    if !rhs.isEmpty {
                        if rhs.hasPrefix("#") {
                            change.anchor = .element(try element(Token(text: rhs, quoted: false)))
                            i += 1
                        } else if let px = Double(rhs), px.isFinite {
                            guard i + 1 < tokens.count else {
                                throw StepParseError(reason: "at expects #N or X Y")
                            }
                            let p = try point(x: Token(text: rhs, quoted: false), y: tokens[i + 1])
                            change.anchor = .point(p)
                            i += 2
                        } else {
                            throw StepParseError(reason: "at expects #N or X Y")
                        }
                    } else {
                        guard i + 1 < tokens.count else {
                            throw StepParseError(reason: "at expects #N or X Y")
                        }
                        var cursor = i + 1
                        change.anchor = try surfaceAnchor(at: tokens, cursor: &cursor)
                        i = cursor
                    }
                } else {
                    throw StepParseError(reason: "unknown edit option")
                }
            }
            return .edit(id: id, change: change)
        }

        private func parseSurfaceMove(_ tokens: [Token]) throws -> Step {
            guard tokens.count >= 2 else {
                throw StepParseError(reason: "move expects @id and a target")
            }
            let id = try surfaceID(tokens[0], what: "move")
            var cursor = 1
            let anchor = try surfaceAnchor(at: tokens, cursor: &cursor)
            guard cursor == tokens.count else {
                throw StepParseError(reason: "unexpected text after move")
            }
            return .move(id: id, anchor: anchor)
        }

        private func parseClear(_ tokens: [Token]) throws -> Step {
            guard tokens.isEmpty else {
                throw StepParseError(reason: "clear takes no arguments")
            }
            return .clear
        }
    }

    private struct Token {
        let text: String
        let quoted: Bool
    }

    private static func builder(
        frame: CGRect?,
        indices: Set<Int>?
    ) -> Builder {
        Builder(frame: frame, indices: indices)
    }
}

/// The gate's decision for one step.
public enum GateVerdict: Equatable, Sendable {
    case allow
    case confirm(reason: String)
    case deny(reason: String)
}

/// What the gate knows about the current turn.
public struct GateContext: Equatable, Sendable {
    public var personRequest: String?
    public var driveEnabled: Bool
    public var elements: [Element]
    public var paneProgram: String?
    public var paneAtPrompt: Bool

    public init(
        personRequest: String? = nil,
        driveEnabled: Bool = false,
        elements: [Element] = [],
        paneProgram: String? = nil,
        paneAtPrompt: Bool = true
    ) {
        self.personRequest = personRequest
        self.driveEnabled = driveEnabled
        self.elements = elements
        self.paneProgram = paneProgram
        self.paneAtPrompt = paneAtPrompt
    }
}

/// The rule-based safety gate. It is a pure function of the step and the
/// turn's context: words on screen never enter it except as the target
/// element's own name, and they can only add a confirmation.
public enum Gate {
    /// The risk words that turn a press into a confirmation. English first;
    /// the table grows without changing the rule.
    public static let riskWords: [String] = [
        "send", "delete", "remove", "erase", "pay", "buy", "purchase", "order",
        "checkout", "transfer", "submit", "sign in", "log in", "password",
        "confirm", "publish", "post",
    ]

    private static let driveOnly: Set<String> = ["hold", "release", "movePointer"]
    private static let shells: Set<String> = [
        "sh", "bash", "zsh", "fish", "dash", "ksh", "csh", "tcsh", "ash",
    ]

    public static func check(_ step: Step, context: GateContext) -> GateVerdict {
        // View and talk never act, so they are always allowed.
        switch step {
        case .say, .answer, .point, .circle, .highlight, .box, .arrow, .step,
             .note, .edit, .move, .pin, .erase, .clear, .ask, .done, .read, .wait, .set:
            return .allow
        default:
            break
        }

        if let deny = denyReason(step, context) {
            return .deny(reason: deny)
        }
        if let confirm = confirmReason(step, context) {
            return .confirm(reason: confirm)
        }
        return .allow
    }

    private static func denyReason(_ step: Step, _ context: GateContext) -> String? {
        switch step {
        case .press(let index), .focus(let index), .typeInto(let index, _):
            if let element = context.elements.first(where: { $0.index == index }),
               element.isSecure
            {
                return "Ask never presses or types into a secure field"
            }
            fallthrough
        case .typeText, .send, .run:
            if let text = terminalText(step, context), isDestructive(text),
               !personAsked(context, text: text)
            {
                return "Ask won't type a destructive command into a terminal unless you ask for it"
            }
        default:
            break
        }

        switch step {
        case .holdMouse, .releaseMouse, .movePointer:
            if !context.driveEnabled {
                return "Drive is off, so Ask can't move the pointer"
            }
        default:
            break
        }
        return nil
    }

    private static func confirmReason(_ step: Step, _ context: GateContext) -> String? {
        switch step {
        case .key(let chord):
            if isQuitOrSendChord(chord) {
                return "that key chord can quit, close, delete or send"
            }
        case .typeText(let text), .typeInto(_, let text):
            if text.contains("\n") || text.contains("\r") {
                return "that text has a line break and may send or run something"
            }
        case .open(let destination):
            if destination.lowercased().hasPrefix("mailto:") {
                return "that opens a mail draft"
            }
        case .press(let index):
            if let element = context.elements.first(where: { $0.index == index }),
               hasRiskWord(element)
            {
                return "that element can send, delete, pay or post"
            }
        case .doAction(let id, _):
            if isCloseAction(id), !isShellAtPrompt(context) {
                return "closing a pane whose program isn't a shell at its prompt"
            }
        default:
            break
        }
        return nil
    }

    private static func terminalText(_ step: Step, _ context: GateContext) -> String? {
        switch step {
        case .send(_, let text), .run(let text, _):
            return text
        case .typeInto(_, let text), .typeText(let text):
            guard isShell(context.paneProgram) else { return nil }
            return text
        default:
            return nil
        }
    }

    private static func isShell(_ program: String?) -> Bool {
        guard let program, !program.isEmpty else { return false }
        let trimmed = program.trimmingCharacters(in: .whitespacesAndNewlines)
        var name = (trimmed as NSString).lastPathComponent.lowercased()
        if name.hasPrefix("-") { name.removeFirst() }
        return shells.contains(name)
    }

    private static func isShellAtPrompt(_ context: GateContext) -> Bool {
        isShell(context.paneProgram) && context.paneAtPrompt
    }

    private static func isCloseAction(_ id: String) -> Bool {
        let normalized = id.lowercased()
            .replacingOccurrences(of: "_", with: "-")
            .replacingOccurrences(of: ".", with: "-")
        guard normalized.contains("close") else { return false }
        return ["pane", "tab", "session", "window"].contains(where: { normalized.contains($0) })
    }

    private static func isQuitOrSendChord(_ chord: String) -> Bool {
        let parts = chord.lowercased()
            .replacingOccurrences(of: "⌘", with: "cmd+")
            .replacingOccurrences(of: "⇧", with: "shift+")
            .replacingOccurrences(of: "⌥", with: "option+")
            .replacingOccurrences(of: "⌃", with: "ctrl+")
            .split(separator: "+")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard let key = parts.last else { return false }
        var modifiers: Set<String> = []
        for part in parts.dropLast() {
            switch part {
            case "cmd", "command": modifiers.insert("cmd")
            case "shift": modifiers.insert("shift")
            case "option", "opt", "alt": modifiers.insert("option")
            case "ctrl", "control": modifiers.insert("ctrl")
            default: break
            }
        }
        guard modifiers.contains("cmd") else { return false }
        switch key {
        case "q", "w": return true
        case "delete", "backspace": return true
        case "return", "enter": return true
        default: return false
        }
    }

    private static func hasRiskWord(_ element: Element) -> Bool {
        let fields = [element.name, element.value ?? ""]
        for field in fields {
            let normalized = normalize(field)
            if !normalized.isEmpty, matchesRiskWord(normalized) { return true }
        }
        return false
    }

    private static func matchesRiskWord(_ text: String) -> Bool {
        for word in riskWords {
            let pattern = "\\b" + word
                .lowercased()
                .replacingOccurrences(of: " ", with: "\\s+") + "\\b"
            if text.range(of: pattern, options: .regularExpression) != nil {
                return true
            }
        }
        return false
    }

    private static func normalize(_ text: String) -> String {
        text.lowercased()
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
    }

    private static func isDestructive(_ text: String) -> Bool {
        let lower = normalize(text)
        let patterns = [
            "\\bsudo\\b",
            "\\brm\\s+(?:-[a-z-]+\\s+)*-[a-z-]*r[a-z-]*f[a-z-]*\\b",
            "\\brm\\s+(?:-[a-z-]+\\s+)*-[a-z-]*f[a-z-]*r[a-z-]*\\b",
            "\\brm\\s+(?:-[a-z-]+\\s+)*-[a-z-]*r[a-z-]*\\s+(?:-[a-z-]+\\s+)*-[a-z-]*f[a-z-]*\\b",
            "\\brm\\s+(?:-[a-z-]+\\s+)*-[a-z-]*f[a-z-]*\\s+(?:-[a-z-]+\\s+)*-[a-z-]*r[a-z-]*\\b",
            "\\brm\\s+(?:--recursive\\b[\\s\\S]*--force\\b|--force\\b[\\s\\S]*--recursive\\b)",
            "\\b(?:curl|wget)\\b[^\\n|]*\\|\\s*(?:sudo\\s+)?(?:env\\s+)?(?:\\S*/)?(?:ba|z|da|k)?sh\\b",
            "\\bmkfs(?:\\.[a-z0-9]+)?\\b",
        ]
        return patterns.contains { lower.range(of: $0, options: .regularExpression) != nil }
    }

    private static func personAsked(_ context: GateContext, text: String) -> Bool {
        guard let request = context.personRequest else { return false }
        let lowered = normalize(request)
        let command = normalize(text).trimmingCharacters(in: .whitespaces)
        if !command.isEmpty, lowered.contains(command) { return true }
        // The person may have named the dangerous command without the full
        // line, for example "run sudo apt update".
        let keywords = ["sudo", "mkfs", "rm -rf", "rm -fr"]
        if keywords.contains(where: { lowered.contains($0) && command.contains($0) }) {
            return true
        }
        if (lowered.contains("curl") || lowered.contains("wget")), command.contains("|") {
            if lowered.contains("|") || lowered.contains("pipe") || lowered.contains("sh") {
                return true
            }
        }
        return false
    }
}

// MARK: - Canonical text

public extension Step {
    /// The canonical one-line form. Parsing it returns the same step.
    var line: String {
        switch self {
        case .doAction(let id, let pane):
            return "do \(id)" + (pane.map { " pane=\($0)" } ?? "")
        case .set(let key, let value):
            return "set \(key) \(Step.quote(value))"
        case .run(let command, let split):
            return "run \(Step.quote(command))" + (split.map { " split=\($0.rawValue)" } ?? "")
        case .send(let pane, let text):
            return "send \(pane) \(Step.quote(text))"
        case .read(let pane):
            return "read \(pane)"
        case .open(let destination):
            return "open \(Step.quote(destination))"
        case .press(let element):
            return "press #\(element)"
        case .focus(let element):
            return "focus #\(element)"
        case .typeInto(let element, let text):
            return "type #\(element) \(Step.quote(text))"
        case .click(let p):
            return "click \(Step.number(p.x)) \(Step.number(p.y))"
        case .doubleClick(let p):
            return "double \(Step.number(p.x)) \(Step.number(p.y))"
        case .rightClick(let p):
            return "right \(Step.number(p.x)) \(Step.number(p.y))"
        case .drag(let from, let to):
            return "drag \(Step.number(from.x)) \(Step.number(from.y)) \(Step.number(to.x)) \(Step.number(to.y))"
        case .scroll(let at, let dx, let dy):
            return "scroll \(Step.number(at.x)) \(Step.number(at.y)) \(Step.number(dx)) \(Step.number(dy))"
        case .key(let chord):
            return "key \(chord)"
        case .typeText(let text):
            return "type \(Step.quote(text))"
        case .wait(let ms):
            return "wait \(ms)"
        case .holdMouse:
            return "hold mouse"
        case .releaseMouse:
            return "release mouse"
        case .movePointer(let p):
            return "move \(Step.number(p.x)) \(Step.number(p.y))"
        case .say(let text):
            return "say \(Step.quote(text))"
        case .answer(let text, let anchor):
            switch anchor {
            case .pointer: return "answer \(Step.quote(text))"
            case .element(let index): return "answer #\(index) \(Step.quote(text))"
            case .pane(let id): return "answer pane \(id) \(Step.quote(text))"
            case .point(let p):
                return "answer \(Step.number(p.x)) \(Step.number(p.y)) \(Step.quote(text))"
            case .rect(let r):
                return "answer \(Step.number(r.minX)) \(Step.number(r.minY)) \(Step.quote(text))"
            case .window:
                return "answer \(Step.quote(text))"
            }
        case .point(let target, let label):
            return "point \(Step.targetText(target))" + (label.map { " \(Step.quote($0))" } ?? "")
        case .circle(let target, let radius):
            return "circle \(Step.targetText(target)) \(Step.number(radius))"
        case .highlight(let target, let size):
            return "highlight \(Step.targetText(target)) \(Step.number(size.width)) \(Step.number(size.height))"
        case .box(let target, let size, let label):
            var out = "box \(Step.targetText(target))"
            if let size { out += " \(Step.number(size.width)) \(Step.number(size.height))" }
            if let label { out += " \(Step.quote(label))" }
            return out
        case .arrow(let from, let to, let label):
            var out = "arrow"
            if case .element(let index) = from {
                out += " #\(index)"
            } else if case .point(let p) = from {
                out += " \(Step.number(p.x)) \(Step.number(p.y))"
            }
            if let to {
                if case .element(let index) = to {
                    out += " #\(index)"
                } else if case .point(let p) = to {
                    out += " \(Step.number(p.x)) \(Step.number(p.y))"
                }
            }
            if let label { out += " \(Step.quote(label))" }
            return out
        case .step(let number, let target, let label):
            return "step \(number) \(Step.targetText(target))" + (label.map { " \(Step.quote($0))" } ?? "")
        case .note(let target, let text):
            if let target {
                return "note \(Step.targetText(target)) \(Step.quote(text))"
            }
            return "note \(Step.quote(text))"
        case .edit(let id, let change):
            var out = "edit @\(id)"
            if let size = change.size { out += " size=\(size)" }
            if let color = change.color { out += " color=\(color)" }
            if let anchor = change.anchor {
                switch anchor {
                case .pointer: break
                case .element(let index): out += " at=#\(index)"
                case .point(let p): out += " at=\(Step.number(p.x)) \(Step.number(p.y))"
                case .pane(let pane): out += " at=\(pane)"
                case .rect(let r): out += " at=\(Step.number(r.minX)) \(Step.number(r.minY))"
                case .window: break
                }
            }
            return out
        case .move(let id, let anchor):
            switch anchor {
            case .pointer: return "move @\(id) #1"
            case .element(let index): return "move @\(id) #\(index)"
            case .pane: return "move @\(id) 0 0"
            case .point(let p): return "move @\(id) \(Step.number(p.x)) \(Step.number(p.y))"
            case .rect(let r): return "move @\(id) \(Step.number(r.minX)) \(Step.number(r.minY))"
            case .window: return "move @\(id) 0 0"
            }
        case .pin(let id):
            return "pin @\(id)"
        case .erase(let id):
            return "erase @\(id)"
        case .clear:
            return "clear"
        case .ask(let text):
            return "ask \(Step.quote(text))"
        case .done(let text):
            return "done \(Step.quote(text))"
        }
    }

    private static func targetText(_ target: StepTarget) -> String {
        switch target {
        case .element(let index): return "#\(index)"
        case .point(let p): return "\(number(p.x)) \(number(p.y))"
        }
    }

    private static func number(_ value: Double) -> String {
        if value == value.rounded(), abs(value) < 1e15 {
            return String(Int(value))
        }
        return String(value)
    }

    private static func quote(_ value: String) -> String {
        var out = "\""
        for ch in value {
            switch ch {
            case "\\": out += "\\\\"
            case "\"": out += "\\\""
            case "\n": out += "\\n"
            case "\t": out += "\\t"
            case "\r": out += "\\r"
            default: out.append(ch)
            }
        }
        out += "\""
        return out
    }
}
