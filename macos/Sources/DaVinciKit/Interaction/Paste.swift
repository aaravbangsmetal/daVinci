import Foundation

/// One `PASTE` event's payload. The daemon, not the app, wraps bracketed paste
/// in the escape sequence the program has enabled, so `text` is always raw.
public struct PasteChunk: Equatable, Sendable {
    public let id: UInt32
    public let text: String
    public let isLast: Bool

    public init(id: UInt32, text: String, isLast: Bool) {
        self.id = id
        self.text = text
        self.isLast = isLast
    }
}

public enum PasteChunker {
    /// Upper bound for one paste event. Larger pastes split into a contiguous
    /// run of chunks sharing no work with other pastes.
    public static let maxChunkBytes = 64 * 1024

    /// Split `text` on grapheme boundaries without exceeding `maxBytes` of
    /// UTF-8 per chunk. A lone grapheme larger than the limit is sent alone so
    /// a multi-scalar character is never cut. An empty paste sends nothing.
    public static func chunks(
        of text: String,
        startingAt firstID: UInt32 = 1,
        maxBytes: Int = maxChunkBytes
    ) -> [PasteChunk] {
        guard !text.isEmpty else { return [] }
        let limit = max(1, maxBytes)
        var chunks: [PasteChunk] = []
        var current = ""
        var currentBytes = 0
        var id = firstID

        func flush(isLast: Bool) {
            guard !current.isEmpty else { return }
            chunks.append(PasteChunk(id: id, text: current, isLast: isLast))
            id = id &+ 1
            current = ""
            currentBytes = 0
        }

        for character in text {
            let bytes = character.utf8.count
            if currentBytes > 0, currentBytes + bytes > limit {
                flush(isLast: false)
            }
            current.append(character)
            currentBytes += bytes
        }
        if !current.isEmpty {
            chunks.append(PasteChunk(id: id, text: current, isLast: true))
        }
        return chunks
    }
}

/// Sends paste chunks to the pane. The client adapter turns these into the
/// protocol's `PASTE` events; the daemon decides bracketed paste and chunk
/// ordering against authoritative modes.
@MainActor
public protocol PasteSink: AnyObject {
    func sendPaste(_ chunk: PasteChunk)
}

@MainActor
public enum Paste {
    /// Deliver a clipboard string as a contiguous run of paste events.
    /// Returns the number of events sent.
    @discardableResult
    public static func send(
        _ text: String,
        to sink: PasteSink,
        startingAt firstID: UInt32 = 1,
        maxBytes: Int = PasteChunker.maxChunkBytes
    ) -> Int {
        let chunks = PasteChunker.chunks(of: text, startingAt: firstID, maxBytes: maxBytes)
        for chunk in chunks {
            sink.sendPaste(chunk)
        }
        return chunks.count
    }
}
