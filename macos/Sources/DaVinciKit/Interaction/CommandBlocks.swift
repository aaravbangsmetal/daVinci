import Foundation

/// Stable identity for one command block. The app keeps this across screen
/// updates so a result from the shell's command-end mark reaches the block it
/// belongs to even after output has scrolled or a new prompt has appeared.
public struct CommandID: Hashable, Comparable, Sendable {
    public let raw: UInt64

    public init(_ raw: UInt64) {
        self.raw = raw
    }

    public static func < (lhs: CommandID, rhs: CommandID) -> Bool {
        lhs.raw < rhs.raw
    }
}

/// What the shell reported, or has not reported yet, for a command block.
public enum CommandStatus: Equatable, Sendable {
    /// The command is the newest one and its command-end mark is still pending.
    case running
    /// The command-end mark reported exit code zero.
    case succeeded
    /// The command-end mark reported a nonzero exit code.
    case failed(Int32)
    /// The command is over but no exit status arrived, or a prompt was drawn
    /// before its command-end mark.
    case unknown

    public var exitCode: Int32? {
        switch self {
        case .failed(let code): return code
        case .succeeded: return 0
        case .running, .unknown: return nil
        }
    }

    public var isFailure: Bool {
        if case .failed = self { return true }
        return false
    }

    public var isRunning: Bool {
        self == .running
    }
}

/// How prominently a view should draw a command summary. Failures stay quiet
/// but readable; a success is just a duration in secondary text.
public enum CommandSummaryEmphasis: Equatable, Sendable {
    case none
    case subtle
    case failure
}

/// Text for the small status suffix beside a finished command. The view keeps
/// it out of the output text and exposes the spoken form to VoiceOver.
public struct CommandSummary: Equatable, Sendable {
    public let text: String
    public let emphasis: CommandSummaryEmphasis
    public let accessibilityText: String

    public init(
        text: String,
        emphasis: CommandSummaryEmphasis,
        accessibilityText: String
    ) {
        self.text = text
        self.emphasis = emphasis
        self.accessibilityText = accessibilityText
    }

    public var isFailure: Bool {
        emphasis == .failure
    }
}

/// One prompt, the command typed after it and the output that followed.
///
/// A prompt may occupy several physical lines, and so may the command input
/// and the output. `prompt`, `input` and `output` hold the retained line IDs
/// in screen order so navigation and selection never guess from text.
public struct CommandBlock: Equatable, Sendable {
    public let id: CommandID
    public let prompt: [LineID]
    public let input: [LineID]
    public let output: [LineID]
    public private(set) var status: CommandStatus
    public private(set) var duration: TimeInterval?

    public init(
        id: CommandID,
        prompt: [LineID],
        input: [LineID] = [],
        output: [LineID] = [],
        status: CommandStatus = .unknown,
        duration: TimeInterval? = nil
    ) {
        self.id = id
        self.prompt = prompt
        self.input = input
        self.output = output
        self.status = status
        self.duration = duration
    }

    /// True once the user submitted something. A bare prompt is still useful
    /// for jumping but is not a command with output to copy.
    public var isCommand: Bool {
        !input.isEmpty || !output.isEmpty
    }

    public var isRunning: Bool {
        status.isRunning
    }

    public var exitCode: Int32? {
        status.exitCode
    }

    public var promptStart: LineID? {
        prompt.first
    }

    public var outputStart: LineID? {
        output.first
    }

    public var outputEnd: LineID? {
        output.last
    }

    public func contains(_ line: LineID) -> Bool {
        prompt.contains(line) || input.contains(line) || output.contains(line)
    }

    /// The quiet suffix a view can draw after the output. It is nil while the
    /// command runs, when no duration or status is known, and for any
    /// untrusted duration that could not be displayed sanely.
    public var summary: CommandSummary? {
        let durationText = duration.flatMap(CommandDurationText.compact)
        switch status {
        case .running:
            return nil
        case .succeeded:
            guard let durationText else { return nil }
            let spoken = CommandDurationText.spoken(duration).map { " in \($0)" } ?? ""
            return CommandSummary(
                text: durationText,
                emphasis: .subtle,
                accessibilityText: "Command succeeded\(spoken)."
            )
        case .failed(let code):
            let text = [durationText, "exit \(code)"]
                .compactMap { $0 }
                .joined(separator: " · ")
            let spokenDuration = CommandDurationText.spoken(duration).map { " after \($0)" } ?? ""
            return CommandSummary(
                text: text,
                emphasis: .failure,
                accessibilityText: "Command failed with exit code \(code)\(spokenDuration)."
            )
        case .unknown:
            guard let durationText else { return nil }
            let spoken = CommandDurationText.spoken(duration).map { " in \($0)" } ?? ""
            return CommandSummary(
                text: durationText,
                emphasis: .subtle,
                accessibilityText: "Command finished\(spoken)."
            )
        }
    }

    mutating func apply(exitCode: Int32?, duration: TimeInterval?) {
        switch exitCode {
        case .some(0):
            status = .succeeded
        case .some(let code):
            status = .failed(code)
        case .none:
            status = .unknown
        }
        if let duration, duration.isFinite, duration >= 0 {
            self.duration = duration
        } else {
            self.duration = nil
        }
    }
}

/// Direction for prompt-to-prompt navigation.
public enum CommandNavigationDirection: Equatable, Sendable {
    case previous
    case next
}

/// The app's view of shell-integration command marks.
///
/// The terminal frame already carries prompt, input and output roles on its
/// cells. A synchronize pass turns those roles into command blocks with stable
/// identities. Command-end metadata arrives later and is attached by ID, so a
/// new prompt or a screen clear in between cannot move a status onto the wrong
/// command.
public struct CommandBlocks: Sendable {
    public private(set) var blocks: [CommandBlock] = []
    private var nextID: UInt64 = 1

    public init() {}

    public var isEmpty: Bool {
        blocks.isEmpty
    }

    /// The command whose command-end mark is still outstanding, if any. Callers
    /// capture this when the output-start mark arrives and pass it to `finish`.
    public var activeCommandID: CommandID? {
        for block in blocks.reversed() where !block.input.isEmpty {
            return block.status.isRunning ? block.id : nil
        }
        return nil
    }

    public func block(with id: CommandID) -> CommandBlock? {
        blocks.first { $0.id == id }
    }

    public func block(at line: LineID) -> CommandBlock? {
        blocks.first { $0.contains(line) }
    }

    /// The nearest block whose prompt sits above `line`. A cursor inside a
    /// block's output resolves to that block's prompt, so a second move reaches
    /// the prompt before it.
    public func block(preceding line: LineID?, in lines: [TerminalLine]) -> CommandBlock? {
        guard let line else { return blocks.last }
        guard let cursor = lines.index(of: line) else { return blocks.last }

        var result: CommandBlock?
        for block in blocks {
            guard let prompt = block.prompt.first,
                  let promptIndex = lines.index(of: prompt)
            else { continue }
            if promptIndex < cursor {
                result = block
            } else {
                break
            }
        }
        return result
    }

    /// The nearest block whose prompt sits below `line`.
    public func block(following line: LineID?, in lines: [TerminalLine]) -> CommandBlock? {
        guard let line else { return blocks.first }
        guard let cursor = lines.index(of: line) else { return blocks.first }

        return blocks.first { block in
            guard let prompt = block.prompt.first,
                  let promptIndex = lines.index(of: prompt)
            else { return false }
            return promptIndex > cursor
        }
    }

    public func jump(
        from line: LineID?,
        direction: CommandNavigationDirection,
        in lines: [TerminalLine]
    ) -> CommandBlock? {
        switch direction {
        case .previous:
            return block(preceding: line, in: lines)
        case .next:
            return block(following: line, in: lines)
        }
    }

    /// Where a view scrolls and places the cursor to land on a prompt.
    public func promptPoint(
        for block: CommandBlock,
        in lines: [TerminalLine]
    ) -> SelectionPoint? {
        guard let first = block.prompt.first, lines.index(of: first) != nil else {
            return nil
        }
        return SelectionPoint(line: first, column: 0)
    }

    /// The inclusive span of a block's output, or nil when it produced none.
    public func outputRange(
        for block: CommandBlock,
        in lines: [TerminalLine]
    ) -> (start: SelectionPoint, end: SelectionPoint)? {
        guard let first = block.output.first,
              let last = block.output.last,
              let firstIndex = lines.index(of: first),
              let lastIndex = lines.index(of: last),
              firstIndex <= lastIndex
        else { return nil }
        return (
            SelectionPoint(line: first, column: 0),
            SelectionPoint(line: last, column: lines[lastIndex].cells.count)
        )
    }

    /// Plain text of one command's output. Returns nil when the block has no
    /// retained output, so copying must not clear or replace the pasteboard.
    public func outputText(
        for block: CommandBlock,
        in lines: [TerminalLine]
    ) -> String? {
        guard let range = outputRange(for: block, in: lines) else { return nil }
        var selection = SelectionModel()
        selection.begin(at: range.start, kind: .output, in: lines)
        guard let text = selection.text(in: lines), !text.isEmpty else { return nil }
        return text
    }

    /// Select one command's output with the shared output-selection rules.
    @discardableResult
    public func selectOutput(
        of block: CommandBlock,
        in model: inout SelectionModel,
        lines: [TerminalLine]
    ) -> Bool {
        guard let range = outputRange(for: block, in: lines) else { return false }
        model.begin(at: range.start, kind: .output, in: lines)
        return true
    }

    /// Attach the shell's command-end result to a captured block. Unknown IDs
    /// are ignored because their block was cleared or scrolled away.
    @discardableResult
    public mutating func finish(
        _ id: CommandID,
        exitCode: Int32?,
        duration: TimeInterval?
    ) -> Bool {
        guard let index = blocks.firstIndex(where: { $0.id == id }) else {
            return false
        }
        blocks[index].apply(exitCode: exitCode, duration: duration)
        return true
    }

    /// Finish the newest running block. Used when the command-end mark is
    /// drained before the next synchronize pass shows a new prompt.
    @discardableResult
    public mutating func finishActive(
        exitCode: Int32?,
        duration: TimeInterval?
    ) -> Bool {
        guard let id = activeCommandID else { return false }
        return finish(id, exitCode: exitCode, duration: duration)
    }

    /// Recompute block geometry from a full retained-line snapshot.
    ///
    /// Prompt lines form the start of a block even when the prompt wraps over
    /// several rows. Input and output stay attached to the most recent prompt.
    /// Output before any prompt (startup text) is not a command. Blocks whose
    /// prompt and input lines are gone, as after a clear or scrollback
    /// eviction, are dropped with their metadata.
    public mutating func synchronize(with lines: [TerminalLine]) {
        var built: [Builder] = []
        var current: Builder?

        for line in lines {
            switch line.semantic {
            case .prompt:
                if let active = current, active.hasInputOrOutput {
                    built.append(active)
                    current = Builder(prompt: [line.id])
                } else if current != nil {
                    current?.prompt.append(line.id)
                } else {
                    current = Builder(prompt: [line.id])
                }
            case .input:
                if current == nil {
                    current = Builder(prompt: [])
                }
                current?.input.append(line.id)
            case .output:
                // Text before the first prompt belongs to the startup banner or
                // a program, not to a command the user ran.
                if current != nil {
                    current?.output.append(line.id)
                }
            }
        }
        if let current {
            built.append(current)
        }

        let bySignature = Dictionary(
            blocks.map { (BlockSignature(prompt: $0.prompt, input: $0.input), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let byPrompt = Dictionary(
            blocks.compactMap { block in
                block.prompt.isEmpty ? nil : (block.prompt, block)
            },
            uniquingKeysWith: { first, _ in first }
        )

        var assigned = Set<BlockSignature>()
        var result: [CommandBlock] = []
        result.reserveCapacity(built.count)

        for (index, builder) in built.enumerated() {
            let signature = BlockSignature(prompt: builder.prompt, input: builder.input)
            var id: CommandID
            var status: CommandStatus = builder.input.isEmpty ? .unknown : .running
            var duration: TimeInterval?

            if assigned.insert(signature).inserted,
               let old = bySignature[signature] {
                id = old.id
                status = old.status
                duration = old.duration
            } else if !builder.prompt.isEmpty,
                      let old = byPrompt[builder.prompt],
                      old.status.isRunning {
                // Keep the block identity while the user is still typing. No
                // result exists yet, so there is nothing to carry forward.
                id = old.id
            } else {
                id = CommandID(nextID)
                nextID = nextID == .max ? 1 : nextID + 1
            }

            // A newer prompt means any earlier block is over even if its
            // command-end mark was lost.
            if index != built.count - 1, status.isRunning {
                status = .unknown
            }

            result.append(
                CommandBlock(
                    id: id,
                    prompt: builder.prompt,
                    input: builder.input,
                    output: builder.output,
                    status: status,
                    duration: duration
                )
            )
        }

        blocks = result
    }

    /// Drop every block. The view calls this on a terminal reset or when
    /// entering the alternate screen, where prompt marks cannot be trusted.
    public mutating func reset() {
        blocks.removeAll()
    }

    private struct BlockSignature: Hashable {
        var prompt: [LineID]
        var input: [LineID]
    }

    private struct Builder {
        var prompt: [LineID]
        var input: [LineID] = []
        var output: [LineID] = []

        var hasInputOrOutput: Bool {
            !input.isEmpty || !output.isEmpty
        }
    }
}

private enum CommandDurationText {
    static func compact(_ seconds: TimeInterval) -> String? {
        guard seconds.isFinite, seconds >= 0 else { return nil }
        if seconds == 0 { return "0ms" }
        if seconds < 0.001 { return "<1ms" }
        if seconds < 1 {
            return "\(Int((seconds * 1000).rounded()))ms"
        }
        if seconds < 60 {
            let tenths = Int((seconds * 10).rounded())
            return "\(tenths / 10).\(tenths % 10)s"
        }
        let whole = Int(seconds.rounded())
        if whole < 3600 {
            return "\(whole / 60)m \(whole % 60)s"
        }
        let hours = whole / 3600
        let minutes = (whole % 3600) / 60
        return "\(hours)h \(minutes)m"
    }

    static func spoken(_ seconds: TimeInterval?) -> String? {
        guard let seconds else { return nil }
        guard seconds.isFinite, seconds >= 0 else { return nil }
        if seconds < 1 {
            return "\(Int((seconds * 1000).rounded())) milliseconds"
        }
        if seconds < 60 {
            let tenths = Int((seconds * 10).rounded())
            return "\(tenths / 10).\(tenths % 10) seconds"
        }
        let whole = Int(seconds.rounded())
        if whole < 3600 {
            let minutes = whole / 60
            let remainder = whole % 60
            return "\(minutes) minutes \(remainder) seconds"
        }
        let hours = whole / 3600
        let minutes = (whole % 3600) / 60
        return "\(hours) hours \(minutes) minutes"
    }
}
