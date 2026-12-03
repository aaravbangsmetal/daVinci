import Foundation

/// What a paste would do before any byte is sent.
///
/// The daemon still decides bracketed-paste wrapping against the program's
/// authoritative mode. This assessment only lets the app ask for confirmation
/// when a raw paste could execute newlines or control characters.
public struct PasteAssessment: Equatable, Sendable {
    public let byteCount: Int
    public let lineCount: Int
    public let isMultiline: Bool
    public let controlCharacterCount: Int
    public let isLarge: Bool
    public let bracketedPaste: Bool

    public init(
        byteCount: Int,
        lineCount: Int,
        isMultiline: Bool,
        controlCharacterCount: Int,
        isLarge: Bool,
        bracketedPaste: Bool
    ) {
        self.byteCount = byteCount
        self.lineCount = lineCount
        self.isMultiline = isMultiline
        self.controlCharacterCount = controlCharacterCount
        self.isLarge = isLarge
        self.bracketedPaste = bracketedPaste
    }

    public var hasControlCharacters: Bool {
        controlCharacterCount > 0
    }

    /// Bracketed paste makes the program, not the terminal, interpret the
    /// payload, so risky text needs no preview when the mode is active.
    public var requiresPreview: Bool {
        !bracketedPaste && (isMultiline || hasControlCharacters)
    }
}

/// A compact, safe-to-display form of a risky paste. Newlines and control
/// characters become visible symbols so the preview itself can never move the
/// cursor or write a terminal escape sequence.
public struct PastePreview: Equatable, Sendable {
    public let text: String
    public let isTruncated: Bool
    public let byteCount: Int
    public let lineCount: Int
    public let controlCharacterCount: Int

    public init(
        text: String,
        isTruncated: Bool,
        byteCount: Int,
        lineCount: Int,
        controlCharacterCount: Int
    ) {
        self.text = text
        self.isTruncated = isTruncated
        self.byteCount = byteCount
        self.lineCount = lineCount
        self.controlCharacterCount = controlCharacterCount
    }

    public var summary: String {
        var parts = [PasteSafety.byteCount(byteCount)]
        parts.append("\(lineCount) line\(lineCount == 1 ? "" : "s")")
        if controlCharacterCount > 0 {
            parts.append(
                "\(controlCharacterCount) control character\(controlCharacterCount == 1 ? "" : "s")"
            )
        }
        return parts.joined(separator: " · ")
    }
}

/// Sending state for one paste. `sentBytes` advances only after a chunk was
/// handed to the sink, so a progress indicator never runs ahead of delivery.
public struct PasteProgress: Equatable, Sendable {
    public let totalBytes: Int
    public let totalChunks: Int
    public let isLarge: Bool
    public private(set) var sentBytes: Int
    public private(set) var sentChunks: Int

    public init(
        totalBytes: Int,
        totalChunks: Int,
        isLarge: Bool,
        sentBytes: Int = 0,
        sentChunks: Int = 0
    ) {
        self.totalBytes = max(0, totalBytes)
        self.totalChunks = max(0, totalChunks)
        self.isLarge = isLarge
        self.sentBytes = min(max(0, sentBytes), self.totalBytes)
        self.sentChunks = min(max(0, sentChunks), self.totalChunks)
    }

    public var fractionCompleted: Double {
        guard totalBytes > 0 else { return 1 }
        return Double(sentBytes) / Double(totalBytes)
    }

    public var remainingBytes: Int {
        max(0, totalBytes - sentBytes)
    }

    /// Whole percent for a progress indicator. A paste with no bytes is
    /// already complete, so it reads as 100 rather than dividing by zero.
    public var percentCompleted: Int {
        guard totalBytes > 0 else { return 100 }
        return Int((fractionCompleted * 100).rounded(.down))
    }

    /// Compact text for the progress row, e.g. `1.0 KiB of 10.0 MiB`.
    public var displayText: String {
        "\(PasteSafety.byteCount(sentBytes)) of \(PasteSafety.byteCount(totalBytes))"
    }

    /// The same state as a spoken sentence. Progress is rate-limited by the
    /// caller; this only names it so VoiceOver never reads a bare fraction.
    public var accessibilityText: String {
        if isComplete {
            return "Paste complete, \(PasteSafety.byteCount(totalBytes))"
        }
        return "Pasting, \(percentCompleted) percent, \(displayText)"
    }

    public var isComplete: Bool {
        sentChunks >= totalChunks
    }

    mutating func record(_ chunk: PasteChunk) {
        sentBytes = min(totalBytes, sentBytes + chunk.text.utf8.count)
        sentChunks = min(totalChunks, sentChunks + 1)
    }
}

/// Upper bounds and formatting shared by the assessment and its preview.
public enum PasteSafety {
    /// A paste this large gets a progress indicator even when it is safe to
    /// send directly.
    public static let largePasteBytes = PasteChunker.maxChunkBytes

    /// Roughly one terminal line of preview text, plus any ellipsis.
    public static let maxPreviewCharacters = 96

    public static func assess(
        _ text: String,
        bracketedPaste: Bool,
        largeAt largeBytes: Int = largePasteBytes
    ) -> PasteAssessment {
        let byteCount = text.utf8.count
        var controlCharacterCount = 0
        for scalar in text.unicodeScalars {
            if scalar == "\n" || scalar == "\r" { continue }
            if isControl(scalar) {
                controlCharacterCount += 1
            }
        }
        // Use the same newline classification as the preview summary, so a
        // vertical tab or line separator also asks for confirmation.
        let lines = lineCount(of: text)
        let threshold = max(0, largeBytes)
        return PasteAssessment(
            byteCount: byteCount,
            lineCount: lines,
            isMultiline: lines > 1,
            controlCharacterCount: controlCharacterCount,
            isLarge: byteCount > 0 && byteCount >= threshold,
            bracketedPaste: bracketedPaste
        )
    }

    /// Build a single-line preview from at most `maxCharacters` scalars.
    public static func preview(
        of text: String,
        maxCharacters: Int = maxPreviewCharacters
    ) -> PastePreview {
        let limit = max(1, maxCharacters)
        var result = ""
        var shown = 0
        var truncated = false
        for scalar in text.unicodeScalars {
            if shown == limit {
                truncated = true
                break
            }
            result.append(contentsOf: escape(scalar))
            shown += 1
        }
        if truncated {
            result.append("…")
        }
        let assessment = assess(text, bracketedPaste: false)
        return PastePreview(
            text: result,
            isTruncated: truncated,
            byteCount: assessment.byteCount,
            lineCount: assessment.lineCount,
            controlCharacterCount: assessment.controlCharacterCount
        )
    }

    public static func byteCount(_ bytes: Int) -> String {
        let count = max(0, bytes)
        if count < 1024 {
            return "\(count) B"
        }
        let kibibytes = Double(count) / 1024
        if kibibytes < 1024 {
            return String(format: "%.1f KiB", kibibytes)
        }
        return String(format: "%.1f MiB", kibibytes / 1024)
    }

    static func lineCount(of text: String) -> Int {
        guard !text.isEmpty else { return 0 }
        return text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).count
    }

    private static func isControl(_ scalar: Unicode.Scalar) -> Bool {
        let value = scalar.value
        return value < 0x20 || (0x7F...0x9F).contains(value)
    }

    private static func escape(_ scalar: Unicode.Scalar) -> String {
        switch scalar {
        case "\n": return "\u{23CE}"
        case "\r": return "\u{240D}"
        case "\t": return "\u{21E5}"
        default:
            let value = scalar.value
            if value < 0x20 {
                return Unicode.Scalar(0x2400 + value).map(String.init) ?? "?"
            }
            if value == 0x7F {
                return "\u{2421}"
            }
            if (0x80...0x9F).contains(value) {
                return "\u{FFFD}"
            }
            return String(scalar)
        }
    }
}

/// Drives one paste across UI turns so a large payload can report progress and
/// stop on Escape. Chunks are sent whole; a cancelled session never sends the
/// chunks it still holds. The daemon only queues a paste after its final
/// chunk, so cancelling before that point writes no partial paste to the PTY.
@MainActor
public final class PasteSession {
    public enum State: Equatable, Sendable {
        /// Risky text is waiting for the compact preview to be confirmed.
        case awaitingConfirmation
        case sending
        case cancelled
        case completed
    }

    public let assessment: PasteAssessment
    public let preview: PastePreview?
    public private(set) var state: State
    public private(set) var progress: PasteProgress

    private let sink: any PasteSink
    private var remaining: ArraySlice<PasteChunk>

    public init(
        text: String,
        bracketedPaste: Bool,
        to sink: any PasteSink,
        startingAt firstID: UInt32 = 1,
        maxBytes: Int = PasteChunker.maxChunkBytes,
        largeAt largeBytes: Int = PasteSafety.largePasteBytes
    ) {
        let chunks = PasteChunker.chunks(of: text, startingAt: firstID, maxBytes: maxBytes)
        let assessment = PasteSafety.assess(text, bracketedPaste: bracketedPaste, largeAt: largeBytes)
        self.sink = sink
        self.remaining = chunks[...]
        self.assessment = assessment
        self.preview = assessment.requiresPreview ? PasteSafety.preview(of: text) : nil
        self.progress = PasteProgress(
            totalBytes: text.utf8.count,
            totalChunks: chunks.count,
            isLarge: assessment.isLarge
        )
        if chunks.isEmpty {
            self.state = .completed
        } else if assessment.requiresPreview {
            self.state = .awaitingConfirmation
        } else {
            self.state = .sending
        }
    }

    public var isActive: Bool {
        state == .awaitingConfirmation || state == .sending
    }

    public var requiresConfirmation: Bool {
        state == .awaitingConfirmation
    }

    /// Accept a previewed risky paste. Returns false when there was nothing to
    /// confirm, so a caller cannot accidentally send a completed or cancelled
    /// session.
    @discardableResult
    public func confirm() -> Bool {
        guard state == .awaitingConfirmation else { return false }
        state = .sending
        return true
    }

    /// Send at most `maxChunks` whole chunks. Call from a display or timer
    /// slice; progress advances after every chunk handed to the sink.
    @discardableResult
    public func sendNext(maxChunks: Int = 1) -> Int {
        guard state == .sending else { return 0 }
        let limit = max(1, maxChunks)
        var sent = 0
        while sent < limit, let chunk = remaining.popFirst() {
            sink.sendPaste(chunk)
            progress.record(chunk)
            sent += 1
            if chunk.isLast {
                remaining = remaining[remaining.endIndex...]
                break
            }
        }
        if remaining.isEmpty {
            state = .completed
        }
        return sent
    }

    /// Finish the session without yielding to the UI. Useful for safe small
    /// pastes and tests.
    @discardableResult
    public func sendAll() -> Int {
        var total = 0
        while state == .sending {
            let sent = sendNext(maxChunks: max(1, remaining.count))
            if sent == 0 { break }
            total += sent
        }
        return total
    }

    /// Drop the chunks that were not sent. Returns their byte count.
    @discardableResult
    public func cancel() -> Int {
        guard isActive else { return 0 }
        let unsent = remaining.reduce(0) { $0 + $1.text.utf8.count }
        remaining = remaining[remaining.endIndex...]
        state = .cancelled
        return unsent
    }

    /// Escape belongs to an active paste and cancels it; once the paste has
    /// finished or been cancelled, the same key reaches the terminal.
    @discardableResult
    public func handleEscape() -> Bool {
        guard isActive else { return false }
        cancel()
        return true
    }
}
