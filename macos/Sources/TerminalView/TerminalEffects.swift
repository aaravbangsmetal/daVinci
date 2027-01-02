import CoreGraphics
import Foundation
import ImageIO

/// Decides whether a view is allowed to schedule a draw. Kept as a value so
/// the hidden, occluded and synchronized-output rules are testable without an
/// AppKit window. `pending` survives a blocked request so the latest frame is
/// drawn once drawing is allowed again; it is cleared only after a real draw.
public struct TerminalRenderGate: Equatable, Sendable {
    public var isVisible: Bool
    public var isSynchronized: Bool
    public private(set) var pending: Bool

    public init(isVisible: Bool = true, isSynchronized: Bool = false) {
        self.isVisible = isVisible
        self.isSynchronized = isSynchronized
        self.pending = false
    }

    public var allowsDraw: Bool { isVisible && !isSynchronized }

    /// Record new state. It coalesces with an earlier request: there is never
    /// more than one pending frame.
    public mutating func invalidate() {
        pending = true
    }

    /// Whether the caller should set `needsDisplay` now. Leaves `pending` set
    /// until `didDraw`, so an occluded display pass cannot lose the request.
    public func displayRequested() -> Bool {
        allowsDraw && pending
    }

    public mutating func didDraw() {
        pending = false
    }
}

/// The phase of a blinking cursor. The view owns an `isOn` copy and flips it,
/// which keeps cursor animation out of the immutable mirror frame. On and off
/// have separate periods, following the system's insertion-point defaults.
public struct TerminalCursorBlink: Equatable, Sendable {
    public var isOn: Bool
    public var onInterval: TimeInterval
    public var offInterval: TimeInterval

    public init(
        isOn: Bool = true,
        onInterval: TimeInterval = TerminalTheme.cursorBlinkFallback,
        offInterval: TimeInterval = TerminalTheme.cursorBlinkFallback
    ) {
        self.isOn = isOn
        self.onInterval = max(0.05, onInterval)
        self.offInterval = max(0.05, offInterval)
    }

    /// How long the new phase stays on screen.
    public var phaseInterval: TimeInterval { isOn ? onInterval : offInterval }

    /// The current phase's period. Kept for callers that show one number.
    public var interval: TimeInterval { phaseInterval }

    @discardableResult
    public mutating func advance() -> Bool {
        isOn.toggle()
        return isOn
    }

    public mutating func reset() {
        isOn = true
    }
}

/// A bounded cache of decoded inline images. The engine's render state reports
/// placements; this cache holds the pixels so a redraw does not decode them
/// again. Eviction is least-recently-used and memory pressure may drop half or
/// all of the cache. It is safe to call from the render thread because every
/// entry is guarded by one lock.
public final class TerminalImageCache: @unchecked Sendable {
    public struct Stats: Equatable, Sendable {
        public var count: Int
        public var bytes: Int

        public init(count: Int, bytes: Int) {
            self.count = count
            self.bytes = bytes
        }
    }

    public let byteBudget: Int

    private struct Entry {
        var image: CGImage
        var bytes: Int
        var lastUsed: UInt64
    }

    private let lock = NSLock()
    private var entries: [UInt32: Entry] = [:]
    private var totalBytes = 0
    private var clock: UInt64 = 0
    private var pressureSource: (any DispatchSourceMemoryPressure)?

    public init(byteBudget: Int = 32 * 1024 * 1024) {
        self.byteBudget = max(0, byteBudget)
    }

    deinit {
        pressureSource?.cancel()
    }

    public var stats: Stats {
        lock.lock()
        defer { lock.unlock() }
        return Stats(count: entries.count, bytes: totalBytes)
    }

    /// Decode every image the frame carried. A placement with no bytes is a
    /// placeholder that stays out of the cache. A decode failure is ignored:
    /// the renderer draws the same placeholder as a missing image.
    public func ingest(_ images: [TerminalImage]) {
        for image in images {
            guard let data = image.data, let decoded = Self.decode(data) else { continue }
            store(decoded, id: image.id)
        }
    }

    /// Insert or replace one image. An image larger than the whole budget is
    /// rejected rather than evicting everything for something that cannot fit.
    public func store(_ image: CGImage, id: UInt32) {
        let bytes = Self.byteCount(of: image)
        guard bytes > 0, bytes <= byteBudget else { return }
        lock.lock()
        defer { lock.unlock() }
        if let previous = entries.removeValue(forKey: id) {
            totalBytes -= previous.bytes
        }
        clock &+= 1
        entries[id] = Entry(image: image, bytes: bytes, lastUsed: clock)
        totalBytes += bytes
        evict(to: byteBudget)
    }

    public func image(for id: UInt32) -> CGImage? {
        lock.lock()
        defer { lock.unlock() }
        guard var entry = entries[id] else { return nil }
        clock &+= 1
        entry.lastUsed = clock
        entries[id] = entry
        return entry.image
    }

    public func removeAll() {
        lock.lock()
        defer { lock.unlock() }
        entries.removeAll(keepingCapacity: false)
        totalBytes = 0
    }

    /// Warning keeps the most recent half; critical drops everything so a
    /// background pane cannot compete with the rest of the app for memory.
    public func handleMemoryPressure(critical: Bool) {
        lock.lock()
        defer { lock.unlock() }
        evict(to: critical ? 0 : byteBudget / 2)
    }

    /// Start one memory-pressure source per cache. Idempotent.
    public func startMemoryPressureMonitoring() {
        lock.lock()
        let alreadyMonitoring = pressureSource != nil
        lock.unlock()
        guard !alreadyMonitoring else { return }

        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.warning, .critical],
            queue: .global(qos: .utility)
        )
        source.setEventHandler { [weak self, weak source] in
            guard let self else { return }
            let critical = source?.data.contains(.critical) ?? true
            self.handleMemoryPressure(critical: critical)
        }
        source.resume()

        lock.lock()
        pressureSource = source
        lock.unlock()
    }

    private func evict(to target: Int) {
        guard totalBytes > target else { return }
        while totalBytes > target, let oldest = entries.min(by: { $0.value.lastUsed < $1.value.lastUsed }) {
            totalBytes -= oldest.value.bytes
            entries.removeValue(forKey: oldest.key)
        }
    }

    private static func byteCount(of image: CGImage) -> Int {
        image.height * max(0, image.bytesPerRow)
    }

    private static func decode(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
}

/// Target clipboard buffer for a program clipboard write (OSC 52 or Kitty
/// clipboard protocol). Values match the wire and C ABI discriminants.
public enum TerminalClipboardLocation: UInt32, Equatable, Sendable {
    case standard = 0
    case selection = 1
    case primary = 2
}

/// One MIME-tagged representation inside an atomic clipboard write.
public struct TerminalClipboardPart: Equatable, Sendable {
    public let mime: String
    public let data: Data

    public init(mime: String, data: Data) {
        self.mime = mime
        self.data = data
    }
}

/// Safe pasteboard operation resolved from an untrusted terminal clipboard write.
public enum TerminalClipboardAction: Equatable, Sendable {
    case clear
    case write(plainText: String?, html: String?)
}

/// A validated program clipboard write bounded to the engine and protocol limits.
/// MIME types and payloads are untrusted program bytes and must never be logged.
public struct TerminalClipboardWrite: Equatable, Sendable {
    public static let maxParts = 8
    public static let maxMimeBytes = 128
    public static let maxTotalBytes = 64 * 1024

    public let location: TerminalClipboardLocation
    public let parts: [TerminalClipboardPart]

    public var isClear: Bool { parts.isEmpty }

    public init?(location: TerminalClipboardLocation, parts: [TerminalClipboardPart]) {
        guard parts.count <= Self.maxParts else { return nil }
        var totalBytes = 0
        for part in parts {
            let mimeBytes = part.mime.utf8
            guard !mimeBytes.isEmpty, mimeBytes.count <= Self.maxMimeBytes else { return nil }
            guard mimeBytes.allSatisfy({ $0 >= 0x20 && $0 <= 0x7e }) else { return nil }
            guard part.data.count <= Self.maxTotalBytes else { return nil }
            let partBytes = mimeBytes.count + part.data.count
            guard partBytes <= Self.maxTotalBytes - totalBytes else { return nil }
            totalBytes += partBytes
        }
        self.location = location
        self.parts = parts
    }

    /// Resolves this write into a safe macOS pasteboard action, or nil when
    /// it targets an unsupported buffer, carries invalid UTF-8, or contains no
    /// allowlisted representation. File promises and URI lists are never written.
    public var action: TerminalClipboardAction? {
        guard location == .standard else { return nil }
        if parts.isEmpty { return .clear }

        var plainText: String?
        var html: String?
        for part in parts {
            guard let base = Self.allowedMimeBase(part.mime) else { continue }
            guard let text = String(bytes: part.data, encoding: .utf8) else { return nil }
            switch base {
            case "text/plain":
                if plainText == nil { plainText = text }
            case "text/html":
                if html == nil { html = text }
            default:
                break
            }
        }
        guard plainText != nil || html != nil else { return nil }
        return .write(plainText: plainText, html: html)
    }

    private static func allowedMimeBase(_ raw: String) -> String? {
        let segments = raw.split(separator: ";", omittingEmptySubsequences: false)
        guard let first = segments.first else { return nil }
        let base = trimSpaces(first).lowercased()
        guard base == "text/plain" || base == "text/html" else { return nil }
        for parameter in segments.dropFirst() {
            let trimmed = trimSpaces(parameter).lowercased()
            guard trimmed == "charset=utf-8" || trimmed == "charset=\"utf-8\"" else {
                return nil
            }
        }
        return base
    }

    private static func trimSpaces(_ slice: Substring) -> Substring {
        var result = slice
        while result.first == " " { result = result.dropFirst() }
        while result.last == " " { result = result.dropLast() }
        return result
    }
}
