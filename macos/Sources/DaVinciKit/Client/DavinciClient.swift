import CDavinci
import Foundation
import Input
import TerminalBridge
import TerminalView

public enum DavinciClientError: Error, Equatable, Sendable {
    case status(UInt32)
    case daemon(code: String, message: String)
    case invalidFrame
    case invalidPaneID
    case responseTooLarge
}

/// The C ABI's scroll kinds. Values keep their wire/ABI order.
public enum TerminalScrollKind: UInt32, Sendable {
    case up = 0
    case down = 1
    case top = 2
    case bottom = 3
    case absolute = 4
}

private final class WakeBox: @unchecked Sendable {
    var handler: (@MainActor @Sendable () -> Void)?
}

/// A bounded Swift wrapper over the C client ABI. The C client owns the I/O
/// thread; this type only marshals values and never blocks the main thread on
/// a control request (callers run requests on a utility queue).
public final class DavinciClient: @unchecked Sendable {
    private let handle: OpaquePointer
    private let wakeBox: WakeBox
    private let stateLock = NSLock()
    private var remoteConnection = false
    private var nextRequestID: UInt64 = 1

    public init(onWake: @escaping @MainActor @Sendable () -> Void) throws {
        let box = WakeBox()
        box.handler = onWake
        guard let client = davinci_client_new({ context in
            guard let context else { return }
            let box = Unmanaged<WakeBox>.fromOpaque(context).takeUnretainedValue()
            Task { @MainActor in
                box.handler?()
            }
        }, Unmanaged.passUnretained(box).toOpaque()) else {
            throw DavinciClientError.status(DAVINCI_OUT_OF_MEMORY.rawValue)
        }
        self.handle = client
        self.wakeBox = box
    }

    deinit {
        davinci_client_free(handle)
        wakeBox.handler = nil
    }

    /// Replace the handler after the owning view exists. The handler runs on
    /// the main actor and must not call back into the client synchronously.
    public func setWakeHandler(_ handler: @escaping @MainActor @Sendable () -> Void) {
        wakeBox.handler = handler
    }

    public static var abiVersion: UInt32 {
        davinci_client_abi_version()
    }

    public var isRemote: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return remoteConnection
    }

    public func connect(socketPath: String) throws {
        stateLock.lock()
        remoteConnection = false
        stateLock.unlock()
        try socketPath.withCString { path in
            try Self.check(davinci_client_connect(handle, path))
        }
    }

    /// Connects through the system SSH client and `davincid bridge`. The
    /// destination is one argument; the transport rejects option-like and
    /// control-character names before starting a process. A nil port lets the
    /// user's SSH config decide.
    public func connectRemote(destination: String, port: UInt16?) throws {
        stateLock.lock()
        remoteConnection = true
        stateLock.unlock()
        try destination.withCString { host in
            try Self.check(
                davinci_client_connect_remote(handle, host, port ?? 0)
            )
        }
    }

    /// Sends one control request on a short-lived connection and returns its
    /// `result` object. The request method and parameter object are validated
    /// by the daemon, never by this wrapper.
    public func request(
        method: String,
        params: [String: Any] = [:],
        timeout: TimeInterval = 10
    ) throws -> [String: Any] {
        let data: Data
        if params.isEmpty {
            data = Data("{}".utf8)
        } else {
            data = try JSONSerialization.data(withJSONObject: params)
        }
        let requestID = nextRequestID
        nextRequestID &+= 1

        try method.withCString { name in
            try data.withUnsafeBytes { bytes in
                let base = bytes.bindMemory(to: UInt8.self).baseAddress
                return try Self.check(davinci_client_request(handle, requestID, name, base, bytes.count))
            }
        }

        var length = 0
        try Self.check(davinci_client_response(handle, nil, 0, &length))
        guard length > 0 else { throw DavinciClientError.invalidFrame }
        guard length <= 256 * 1024 else { throw DavinciClientError.responseTooLarge }

        var buffer = [UInt8](repeating: 0, count: length)
        var written = 0
        try buffer.withUnsafeMutableBufferPointer { pointer in
            try Self.check(
                davinci_client_response(handle, pointer.baseAddress, pointer.count, &written)
            )
        }
        guard written == length else { throw DavinciClientError.invalidFrame }
        guard let object = try JSONSerialization.jsonObject(with: Data(buffer)) as? [String: Any] else {
            throw DavinciClientError.invalidFrame
        }
        if let error = object["error"] as? [String: Any] {
            throw DavinciClientError.daemon(
                code: error["code"] as? String ?? "error",
                message: error["message"] as? String ?? "The daemon rejected the request."
            )
        }
        guard let result = object["result"] as? [String: Any] else {
            throw DavinciClientError.invalidFrame
        }
        return result
    }

    public var connectionState: UInt8 {
        davinci_client_connection_state(handle)
    }

    @discardableResult
    public func attach(paneID: String, size: PaneViewSize) throws -> UInt64 {
        let pane = try Self.paneIDBytes(paneID)
        var view = davinci_view_size(
            size: MemoryLayout<davinci_view_size>.size,
            cols: UInt16(clamping: size.cols),
            rows: UInt16(clamping: size.rows),
            cell_width: UInt16(clamping: size.cellWidth),
            cell_height: UInt16(clamping: size.cellHeight)
        )
        var stream: UInt64 = 0
        try pane.withUnsafeBufferPointer { bytes in
            try withUnsafePointer(to: &view) { viewPointer in
                try Self.check(davinci_client_attach(handle, bytes.baseAddress, viewPointer, &stream))
            }
        }
        return stream
    }

    public func detach(streamID: UInt64) throws {
        try Self.check(davinci_client_detach(handle, streamID))
    }

    public func setViewSize(streamID: UInt64, size: PaneViewSize) throws {
        var view = davinci_view_size(
            size: MemoryLayout<davinci_view_size>.size,
            cols: UInt16(clamping: size.cols),
            rows: UInt16(clamping: size.rows),
            cell_width: UInt16(clamping: size.cellWidth),
            cell_height: UInt16(clamping: size.cellHeight)
        )
        try withUnsafePointer(to: &view) { pointer in
            try Self.check(davinci_client_set_view_size(handle, streamID, pointer))
        }
    }

    public func sendText(streamID: UInt64, text: String) throws {
        let bytes = Array(text.utf8)
        try bytes.withUnsafeBufferPointer { buffer in
            try Self.check(
                davinci_client_send_text(handle, streamID, buffer.baseAddress, buffer.count)
            )
        }
    }

    public func sendKey(streamID: UInt64, event: TerminalKeyEvent) throws {
        let text = Array(event.text.utf8)
        var key = davinci_key()
        key.size = MemoryLayout<davinci_key>.size
        key.action = event.action.rawValue
        key.flags = event.flags
        key.mods = event.mods.rawValue
        key.consumed_mods = event.consumedMods.rawValue
        key.key = event.key
        key.unshifted = event.unshifted
        try text.withUnsafeBufferPointer { buffer in
            key.text = buffer.baseAddress
            key.text_len = buffer.count
            try withUnsafePointer(to: &key) { pointer in
                try Self.check(davinci_client_send_key(handle, streamID, pointer))
            }
        }
    }

    /// Splits a paste into bounded chunks with one paste ID, marking only the
    /// last chunk so the daemon assembles it as one atomic paste.
    public func sendPaste(streamID: UInt64, text: String) throws {
        let bytes = Array(text.utf8)
        let chunk = 64 * 1024
        let pasteID = UInt32.random(in: 1...UInt32.max)
        if bytes.isEmpty {
            try Self.check(davinci_client_send_paste(handle, streamID, pasteID, 1, nil, 0))
            return
        }
        var offset = 0
        while offset < bytes.count {
            let end = min(bytes.count, offset + chunk)
            let last = end == bytes.count
            try bytes[offset..<end].withUnsafeBufferPointer { buffer in
                try Self.check(
                    davinci_client_send_paste(
                        handle,
                        streamID,
                        pasteID,
                        last ? 1 : 0,
                        buffer.baseAddress,
                        buffer.count
                    )
                )
            }
            offset = end
        }
    }

    /// Send one already-chunked paste event. `Paste.send` uses this so the
    /// app keeps the chunk model while the daemon still owns bracketed paste.
    public func sendPaste(
        streamID: UInt64,
        pasteID: UInt32,
        text: String,
        isLast: Bool
    ) throws {
        let bytes = Array(text.utf8)
        try bytes.withUnsafeBufferPointer { buffer in
            try Self.check(
                davinci_client_send_paste(
                    handle,
                    streamID,
                    pasteID,
                    isLast ? 1 : 0,
                    buffer.baseAddress,
                    buffer.count
                )
            )
        }
    }

    /// Move the mirror viewport. The daemon (or the local mirror) clamps the
    /// result to retained history; the app never invents a scroll position.
    public func scroll(
        streamID: UInt64,
        kind: TerminalScrollKind,
        value: Int32 = 0
    ) throws {
        try Self.check(davinci_client_scroll(handle, streamID, kind.rawValue, value))
    }

    /// Acquires one immutable frame, converts it to the renderer's value
    /// type, and releases the C copy before returning.
    public func acquireTerminalFrame(streamID: UInt64) -> (TerminalFrame, [UInt32])? {
        var pointer: UnsafePointer<davinci_frame>?
        guard davinci_client_acquire_frame(handle, streamID, &pointer) == DAVINCI_OK,
              let frame = pointer
        else { return nil }
        defer {
            davinci_client_release_frame(handle, UnsafeMutablePointer(mutating: frame))
        }
        let dirty = TerminalFrame.davinciDirtyRows(frame)
        return (TerminalFrame.from(davinciFrame: frame), dirty)
    }

    /// The program title the view's mirror last applied, as raw untrusted
    /// bytes bounded by the ABI. Empty when none is set; nil when the view
    /// is gone. Callers display it and never log it.
    public func programTitleBytes(streamID: UInt64) -> [UInt8]? {
        var bytes = [UInt8](repeating: 0, count: Self.titleCapacity)
        var length = 0
        let status = bytes.withUnsafeMutableBufferPointer { buffer in
            davinci_client_title(handle, streamID, buffer.baseAddress, buffer.count, &length)
        }
        guard status == DAVINCI_OK, length <= bytes.count else { return nil }
        bytes.removeSubrange(length...)
        return bytes
    }

    /// The ABI's title bound: the protocol's 1 KiB title limit.
    private static let titleCapacity = 1024

    /// Takes the latest pending program clipboard write for this local view,
    /// or nil when none is queued, the connection is remote, or the data is
    /// outside the bounds. Returned data is untrusted and never logged.
    public func takeClipboardWrite(streamID: UInt64) -> TerminalClipboardWrite? {
        guard !isRemote else { return nil }
        var pointer: UnsafePointer<davinci_clipboard_write>?
        guard davinci_client_take_clipboard(handle, streamID, &pointer) == DAVINCI_OK,
              let write = pointer
        else { return nil }
        defer {
            davinci_client_release_clipboard(handle, UnsafeMutablePointer(mutating: write))
        }
        guard write.pointee.size >= MemoryLayout<davinci_clipboard_write>.size,
              let location = TerminalClipboardLocation(rawValue: write.pointee.location)
        else { return nil }
        let count = Int(write.pointee.part_count)
        guard count <= TerminalClipboardWrite.maxParts else { return nil }

        var parts: [TerminalClipboardPart] = []
        if count > 0 {
            guard let base = write.pointee.parts else { return nil }
            parts.reserveCapacity(count)
            for index in 0..<count {
                let raw = base[index]
                guard raw.size >= MemoryLayout<davinci_clipboard_part>.size else { return nil }
                guard raw.mime_len > 0, raw.mime_len <= TerminalClipboardWrite.maxMimeBytes,
                      let mimePointer = raw.mime
                else { return nil }
                let mimeBytes = UnsafeBufferPointer(start: mimePointer, count: raw.mime_len)
                guard let mime = String(bytes: mimeBytes, encoding: .utf8) else { return nil }
                let data: Data
                if raw.data_len == 0 {
                    data = Data()
                } else {
                    guard let dataPointer = raw.data,
                          raw.data_len <= TerminalClipboardWrite.maxTotalBytes
                    else { return nil }
                    data = Data(bytes: dataPointer, count: raw.data_len)
                }
                parts.append(TerminalClipboardPart(mime: mime, data: data))
            }
        }
        return TerminalClipboardWrite(location: location, parts: parts)
    }

    private static func check(_ status: davinci_status) throws {
        guard status == DAVINCI_OK else {
            throw DavinciClientError.status(status.rawValue)
        }
    }

    private static func paneIDBytes(_ id: String) throws -> [UInt8] {
        guard id.count == 32 else { throw DavinciClientError.invalidPaneID }
        var bytes = [UInt8]()
        bytes.reserveCapacity(16)
        var index = id.startIndex
        while index < id.endIndex {
            let next = id.index(index, offsetBy: 2)
            guard let byte = UInt8(id[index..<next], radix: 16) else {
                throw DavinciClientError.invalidPaneID
            }
            bytes.append(byte)
            index = next
        }
        return bytes
    }
}
