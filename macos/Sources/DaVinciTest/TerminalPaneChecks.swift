import AppKit
import CDavinci
import DaVinciKit
import Darwin
import Foundation
import Input
import TerminalView

@MainActor
enum TerminalPaneChecks {
    static func run(_ check: (String, Bool) -> Void) {
        frameConversionChecks(check)
        renderChecks(check)
        liveSocketChecks(check)
        if ProcessInfo.processInfo.environment["DAVINCI_LIVE_TEST"] == "1" {
            liveRenderChecks(check)
            liveDaemonChecks(check)
        }
    }

    /// Proves the pane builds a real, drawable surface: the surface is in the
    /// window hierarchy, fills the pane, and renders a synthetic frame through
    /// the same draw path the app uses.
    private static func renderChecks(_ check: (String, Bool) -> Void) {
        guard let session = try? TerminalWindowSession() else {
            check("pane: session allocates for a render check", false)
            return
        }
        let window = AppWindow.make(version: "test")
        session.attach(to: window)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        session.paneView.surface.isRenderVisible = true
        session.paneView.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        session.paneView.layoutSubtreeIfNeeded()
        let pane = session.paneView

        check("pane: pane has the window content size", pane.bounds.width > 0 && pane.bounds.height > 0)
        check("pane: surface is a subview of the pane", pane.surface.superview === pane)
        check("pane: surface shares the pane's window", pane.surface.window === window)
        check(
            "pane: surface fills the pane",
            pane.surface.frame == pane.bounds && pane.surface.bounds.width > 0
        )
        check("pane: laid-out surface is drawable", pane.surface.renderGate.isVisible)

        window.makeFirstResponder(nil)
        let click = NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: NSPoint(x: pane.bounds.midX, y: pane.bounds.midY),
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1
        )
        if let click {
            pane.surface.mouseDown(with: click)
        }
        check("pane: a click on the surface focuses the pane", window.firstResponder === pane)

        let prompt = "bunny@host % ls"
        let stub = ScratchFrameSource(frame: syntheticFrame(text: prompt))
        pane.surface.frameSource = stub
        pane.surface.invalidateFrame()
        pane.surface.layoutSubtreeIfNeeded()
        pane.surface.displayIfNeeded()
        let capture = capturePixels(of: pane.surface)

        check("pane: view draw produces a plan", pane.surface.lastPlan != nil)
        check(
            "pane: plan carries the synthesized prompt",
            pane.surface.lastPlan?.textRows.first?.hasPrefix(prompt) == true
        )
        check("pane: synthetic frame draws non-background pixels", (capture?.nonBackground ?? 0) > 20)
        check(
            "pane: synthetic frame keeps its background",
            (capture?.backgroundPixels ?? 0) > (capture?.nonBackground ?? 0)
        )
        window.orderOut(nil as Any?)
    }

    /// Opt-in probe against the real daemon: attach a pane view, wait for the
    /// shell prompt to be drawn, then type a marker and require it to draw.
    private static func liveRenderChecks(_ check: (String, Bool) -> Void) {
        do {
            let client = try DavinciClient(onWake: {})
            try client.connect(socketPath: TerminalDaemonLocator.selectedSocketPath())
            let created = try client.request(method: "window.create")
            guard let paneID = created["pane_id"] as? String else {
                check("pane: live render creates a pane", false)
                return
            }

            let window = AppWindow.make(version: "test")
            let container = NSView(frame: window.contentLayoutRect)
            let pane = TerminalPaneView(client: client)
            container.addSubview(pane)
            pane.frame = container.bounds
            pane.autoresizingMask = [.width, .height]
            window.contentView = container
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
            pane.surface.isRenderVisible = true
            client.setWakeHandler { pane.refresh() }

            let stream = try client.attach(paneID: paneID, size: pane.measuredViewSize())
            pane.begin(streamID: stream)

            let prompt = waitForPlan(pane.surface, timeout: 5) { plan in
                plan.textRows.contains { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            }
            check("pane: live daemon draws the shell prompt", prompt)
            let promptCapture = capturePixels(of: pane.surface)
            check(
                "pane: live prompt draws non-background pixels",
                (promptCapture?.nonBackground ?? 0) > 20
            )

            try client.sendText(streamID: stream, text: "echo LIVE_DRAW_OK\r")
            let marker = waitForPlan(pane.surface, timeout: 3) { plan in
                plan.textRows.contains { $0.contains("LIVE_DRAW_OK") }
            }
            check("pane: live echo redraws the marker", marker)

            try client.detach(streamID: stream)
            if let revision = created["revision"] as? NSNumber {
                _ = try? client.request(
                    method: "pane.close",
                    params: ["pane_id": paneID, "expected_revision": revision.uint64Value]
                )
            }
            window.orderOut(nil as Any?)
        } catch {
            check("pane: live render probe (\(error))", false)
        }
    }

    private static func waitForPlan(
        _ view: TerminalView,
        timeout: TimeInterval,
        where predicate: (TerminalRenderPlan) -> Bool
    ) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let plan = view.lastPlan, predicate(plan) { return true }
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        return view.lastPlan.map(predicate) ?? false
    }

    private struct PixelCapture {
        var nonBackground: Int
        var backgroundPixels: Int
    }

    /// Draws the view into an offscreen bitmap and compares every sample to the
    /// frame's own background, so the check does not depend on the desktop,
    /// window visibility or the window server.
    private static func capturePixels(of view: TerminalView) -> PixelCapture? {
        guard !view.bounds.isEmpty else { return nil }
        let width = max(1, Int(view.bounds.width))
        let height = max(1, Int(view.bounds.height))
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ), let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        view.draw(view.bounds)
        context.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()

        guard let data = rep.bitmapData else { return nil }
        let background = view.lastPlan?.background ?? view.renderer.palette.background
        let samples = rep.samplesPerPixel
        let rowBytes = rep.bytesPerRow
        var nonBackground = 0
        var backgroundPixels = 0
        for y in 0..<rep.pixelsHigh {
            for x in 0..<rep.pixelsWide {
                let offset = y * rowBytes + x * samples
                guard samples >= 3 else { continue }
                let r = CGFloat(data[offset]) / 255
                let g = CGFloat(data[offset + 1]) / 255
                let b = CGFloat(data[offset + 2]) / 255
                let distance = abs(r - background.red)
                    + abs(g - background.green)
                    + abs(b - background.blue)
                if distance > 0.15 {
                    nonBackground += 1
                } else if distance < 0.06 {
                    backgroundPixels += 1
                }
            }
        }
        return PixelCapture(
            nonBackground: nonBackground,
            backgroundPixels: backgroundPixels
        )
    }

    private static func syntheticFrame(text: String) -> TerminalFrame {
        let columns = max(text.count, 1)
        let cells = UnsafeMutablePointer<davinci_cell>.allocate(capacity: columns)
        defer { cells.deallocate() }
        let characters = Array(text)
        for index in 0..<columns {
            var cell = davinci_cell()
            cell.text = index < characters.count
                ? String(characters[index]).unicodeScalars.first!.value
                : 0x20
            cell.fg = UInt32(DAVINCI_COLOR_DEFAULT)
            cell.bg = UInt32(DAVINCI_COLOR_DEFAULT)
            cell.width = 1
            cells[index] = cell
        }

        var frame = davinci_frame()
        frame.size = MemoryLayout<davinci_frame>.size
        frame.cols = UInt32(columns)
        frame.rows = 1
        frame.row_count = 1
        frame.cursor_col = 0
        frame.cursor_visible = 0
        frame.default_fg = UInt32(DAVINCI_COLOR_DEFAULT)
        frame.default_bg = UInt32(DAVINCI_COLOR_DEFAULT)
        frame.cells = UnsafePointer(cells)
        return TerminalFrame.from(davinciFrame: &frame)
    }

    /// Opt-in probe against the account daemon. It creates its own pane, types
    /// a marker command and checks the resulting mirror, then detaches.
    private static func liveDaemonChecks(_ check: (String, Bool) -> Void) {
        do {
            let client = try DavinciClient(onWake: {})
            try client.connect(socketPath: TerminalDaemonLocator.selectedSocketPath())
            let created = try client.request(method: "window.create")
            guard let paneID = created["pane_id"] as? String else {
                check("pane: live daemon creates a pane", false)
                return
            }
            check("pane: live daemon creates a pane", paneID.count == 32)
            let stream = try client.attach(
                paneID: paneID,
                size: PaneViewSize(cols: 80, rows: 24, cellWidth: 8, cellHeight: 16)
            )

            let readyDeadline = Date().addingTimeInterval(3)
            while client.connectionState != 1, Date() < readyDeadline { usleep(20_000) }
            check("pane: live daemon reaches ready", client.connectionState == 1)

            let firstDeadline = Date().addingTimeInterval(3)
            var first: TerminalFrame?
            while first == nil, Date() < firstDeadline {
                first = client.acquireTerminalFrame(streamID: stream)?.0
                if first == nil { usleep(50_000) }
            }
            check("pane: live daemon delivers a frame", first != nil)
            usleep(500_000)

            var echoed = false
            for _ in 0..<3 {
                do {
                    try client.sendText(streamID: stream, text: "echo LIVE_ECHO_OK\r")
                } catch {
                    break
                }
                let echoDeadline = Date().addingTimeInterval(2)
                while !echoed, Date() < echoDeadline {
                    if let frame = client.acquireTerminalFrame(streamID: stream)?.0 {
                        echoed = frame.screenRows.contains { row in
                            row.cells.map(\.text).joined().contains("LIVE_ECHO_OK")
                        }
                    }
                    if !echoed { usleep(100_000) }
                }
                if echoed { break }
                usleep(300_000)
            }
            check("pane: live daemon echoes typed text", echoed)
            try client.detach(streamID: stream)
            if let revision = created["revision"] as? NSNumber {
                _ = try? client.request(
                    method: "pane.close",
                    params: ["pane_id": paneID, "expected_revision": revision.uint64Value]
                )
            }
        } catch {
            check("pane: live daemon probe (\(error))", false)
        }
    }

    private static func frameConversionChecks(_ check: (String, Bool) -> Void) {
        let columns = 5
        let cells = UnsafeMutablePointer<davinci_cell>.allocate(capacity: columns)
        defer { cells.deallocate() }
        for (index, scalar) in "hello".unicodeScalars.enumerated() {
            var cell = davinci_cell()
            cell.text = scalar.value
            cell.fg = UInt32(DAVINCI_COLOR_DEFAULT)
            cell.bg = UInt32(DAVINCI_COLOR_DEFAULT)
            cell.width = 1
            cells[index] = cell
        }

        var frame = davinci_frame()
        frame.size = MemoryLayout<davinci_frame>.size
        frame.cols = UInt32(columns)
        frame.rows = 1
        frame.row_count = 1
        frame.cursor_col = 4
        frame.cursor_row = 0
        frame.cursor_visible = 1
        frame.cursor_style = 1
        frame.default_fg = 0xFFFFFFFF
        frame.default_bg = 0x00000000
        frame.cells = UnsafePointer(cells)
        frame.grapheme_count = 0
        frame.codepoint_count = 0
        frame.dirty_row_count = 0

        let converted = TerminalFrame.from(davinciFrame: &frame)
        let text = converted.screenRows.first?.cells.compactMap { $0.isContinuation ? nil : $0.text }.joined()
        check("pane: C frame converts to renderer text", text == "hello")
        check("pane: C frame carries the cursor", converted.cursor?.column == 4)

        let renderer = CoreTextTerminalRenderer()
        let plan = renderer.plan(converted, in: CGRect(x: 0, y: 0, width: 120, height: 24))
        check("pane: converted frame draws the prompt row", plan.textRows.first?.hasPrefix("hello") == true)
        check("pane: converted frame keeps a cursor plan", plan.cursor != nil)
    }

    private static func liveSocketChecks(_ check: (String, Bool) -> Void) {
        let server: TemporaryDaemon
        do {
            server = try TemporaryDaemon()
        } catch {
            check("pane: temporary daemon starts", false)
            return
        }
        defer { server.stop() }

        let recorder = server.recorder
        do {
            let client = try DavinciClient(onWake: {})
            try client.connect(socketPath: server.path)

            let list = try client.request(method: "window.list")
            let windows = list["windows"] as? [[String: Any]] ?? []
            check("pane: live socket answers window.list", windows.isEmpty)

            let created = try client.request(method: "window.create")
            let paneID = created["pane_id"] as? String ?? ""
            check("pane: live socket creates a pane", paneID.count == 32)

            let stream = try client.attach(
                paneID: paneID,
                size: PaneViewSize(cols: 80, rows: 24, cellWidth: 8, cellHeight: 16)
            )
            check("pane: live socket attach returns a stream", stream != 0)

            let deadline = Date().addingTimeInterval(2)
            while client.connectionState != 1, Date() < deadline {
                usleep(20_000)
            }
            check("pane: live socket reaches ready", client.connectionState == 1)
            usleep(300_000)

            let pane = TerminalPaneView(client: client)
            pane.begin(streamID: stream)
            pane.send(.text("echo hi\r"))
            pane.send(.key(TerminalKeyEvent(action: .press, key: 13, text: "")))
            try client.sendPaste(streamID: stream, text: "pasted")

            let inputDeadline = Date().addingTimeInterval(2)
            while recorder.inputCount < 3, Date() < inputDeadline {
                usleep(20_000)
            }
            check("pane: live socket forwards text", recorder.inputType(32))
            check("pane: live socket forwards a key", recorder.inputType(33))
            check("pane: live socket forwards a paste", recorder.inputType(35))
            check("pane: input frames carry the attached stream", recorder.streams.allSatisfy { $0 == 1 })
            check("pane: text frame carries typed bytes", recorder.payload(32).flatMap { String(data: $0, encoding: .utf8) }?.contains("echo hi") == true)
            check("pane: key frame carries the key code", recorder.payload(33)?.count == 20)
            check("pane: paste frame carries the paste bytes", recorder.payload(35)?.suffix(6) == Data("pasted".utf8))

            // A fast burst must reach the socket in the same order with every
            // character present. This is the regression for lossy input.
            let burstStart = recorder.inputCount
            var burst = ""
            for index in 0..<64 {
                let scalar = UnicodeScalar(65 + index % 26)!
                let piece = String(Character(scalar))
                burst += piece
                pane.send(.text(piece))
            }
            pane.send(.key(TerminalKeyEvent(action: .press, key: 58, text: "")))
            let burstDeadline = Date().addingTimeInterval(3)
            while recorder.inputCount < burstStart + 65, Date() < burstDeadline {
                usleep(20_000)
            }
            let burstText = recorder.orderedPayloads(type: 32)
                .dropFirst()
                .compactMap { String(data: $0, encoding: .utf8) }
                .joined()
            check("pane: a fast burst keeps every character", burstText == burst)
            check("pane: a fast burst keeps its order", burstText.hasSuffix(burst))

            try client.detach(streamID: stream)
            check("pane: live socket detaches", true)
        } catch {
            check("pane: live socket round trip (\(error))", false)
        }
    }
}

/// A deliberately small protocol peer for the app test runner. It speaks the
/// real 24-byte frame and JSON handshake so the test exercises the C client
/// over a Unix socket without depending on the account daemon.
private final class TemporaryDaemon: @unchecked Sendable {
    let path: String
    let recorder = InputRecorder()
    private let listenFD: Int32
    private var running = true
    private var thread: Thread?

    init() throws {
        let name = "davinci-app-test-\(getpid())-\(UInt32.random(in: 1...UInt32.max)).sock"
        path = NSTemporaryDirectory() + name
        listenFD = socket(AF_UNIX, SOCK_STREAM, 0)
        guard listenFD >= 0 else { throw ServerError.socket }
        unlink(path)

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let written = path.withCString { source in
            withUnsafeMutablePointer(to: &address.sun_path) { destination in
                let raw = UnsafeMutableRawPointer(destination).assumingMemoryBound(to: CChar.self)
                return strlcpy(raw, source, 104)
            }
        }
        guard written > 0 else { throw ServerError.bind }
        let length = socklen_t(MemoryLayout<sa_family_t>.size + written + 1)
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listenFD, $0, length)
            }
        }
        guard bound == 0, listen(listenFD, 8) == 0 else { throw ServerError.bind }

        let thread = Thread { [weak self] in self?.run() }
        self.thread = thread
        thread.start()
    }

    func stop() {
        running = false
        close(listenFD)
        unlink(path)
    }

    private func run() {
        while running {
            let client = accept(listenFD, nil, nil)
            if client < 0 { break }
            let thread = Thread { [weak self] in self?.serve(client) }
            thread.start()
        }
    }

    private func serve(_ client: Int32) {
        defer { close(client) }
        guard let hello = readFrame(client), hello.type == 1 else { return }
        guard writeFrame(client, type: 2, payload: Data(Self.welcome.utf8)) else { return }

        while let frame = readFrame(client) {
            switch frame.type {
            case 3:
                guard let request = try? JSONSerialization.jsonObject(with: frame.payload) as? [String: Any],
                      let id = request["request_id"] as? UInt64,
                      let method = request["method"] as? String
                else { return }
                let result: String
                switch method {
                case "window.list":
                    result = "{\"revision\":1,\"windows\":[]}"
                case "window.create":
                    result = """
                    {"window_id":"11111111111111111111111111111111","tab_id":"22222222222222222222222222222222","pane_id":"33333333333333333333333333333333","revision":2}
                    """
                case "pane.create":
                    result = """
                    {"tab_id":"22222222222222222222222222222222","pane_id":"33333333333333333333333333333333","revision":2}
                    """
                case "pane.attach":
                    result = "{\"stream_id\":1,\"epoch\":1}"
                case "pane.detach":
                    result = "{}"
                default:
                    let payload = "{\"request_id\":\(id),\"error\":{\"code\":\"unsupported\",\"message\":\"not in the test peer\"}}"
                    _ = writeFrame(client, type: 4, payload: Data(payload.utf8))
                    continue
                }
                let payload = "{\"request_id\":\(id),\"result\":\(result)}"
                _ = writeFrame(client, type: 4, payload: Data(payload.utf8))
            case 32, 33, 35:
                recorder.record(type: frame.type, stream: frame.stream, payload: frame.payload)
            default:
                break
            }
        }
    }

    private struct Frame {
        let type: UInt8
        let stream: UInt64
        let payload: Data
    }

    private func readFrame(_ fd: Int32) -> Frame? {
        guard let header = readExactly(fd, 24) else { return nil }
        let length = header.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 0, as: UInt32.self) }
        let type = header[4]
        let stream = header.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 8, as: UInt64.self) }
        guard Int(length) <= 1_048_576 else { return nil }
        let payload = length == 0 ? Data() : readExactly(fd, Int(length))
        guard let payload else { return nil }
        return Frame(type: type, stream: stream, payload: payload)
    }

    private func writeFrame(_ fd: Int32, type: UInt8, payload: Data) -> Bool {
        var header = [UInt8](repeating: 0, count: 24)
        let length = UInt32(payload.count)
        withUnsafeBytes(of: length.littleEndian) { header.replaceSubrange(0..<4, with: $0) }
        header[4] = type
        return writeAll(fd, Data(header)) && writeAll(fd, payload)
    }

    private func readExactly(_ fd: Int32, _ count: Int) -> Data? {
        var data = Data(count: count)
        let read = data.withUnsafeMutableBytes { buffer -> Int in
            guard let base = buffer.baseAddress else { return -1 }
            var offset = 0
            while offset < count {
                let result = Darwin.read(fd, base.advanced(by: offset), count - offset)
                if result <= 0 { return result }
                offset += result
            }
            return offset
        }
        return read == count ? data : nil
    }

    private func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { buffer -> Bool in
            guard let base = buffer.baseAddress else { return true }
            var offset = 0
            while offset < data.count {
                let result = Darwin.write(fd, base.advanced(by: offset), data.count - offset)
                if result <= 0 { return false }
                offset += result
            }
            return true
        }
    }

    private enum ServerError: Error { case socket, bind }

    private static let welcome = """
    {"version":0,"daemon_id":"00000000000000000000000000000001","engine_build_id":"libghostty-vt-1.0.2","limits":{"frame_payload_bytes":1048576,"clients":64,"windows":64,"tabs":512,"panes":256,"control_json_depth":16,"queued_bytes_per_stream":4194304,"queued_bytes_per_client":16777216,"input_bytes_per_pane":16777216,"snapshot_bytes":536870912,"snapshot_chunk_bytes":65536,"image_bytes_per_pane":67108864}}
    """
}

private final class InputRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var types: [UInt8] = []
    private var payloads: [UInt8: Data] = [:]
    private var streamIDs: [UInt64] = []
    private var orderedPayloads: [(type: UInt8, payload: Data)] = []

    var inputCount: Int {
        lock.lock(); defer { lock.unlock() }
        return types.count
    }

    var streams: [UInt64] {
        lock.lock(); defer { lock.unlock() }
        return streamIDs
    }

    func record(type: UInt8, stream: UInt64, payload: Data) {
        lock.lock(); defer { lock.unlock() }
        types.append(type)
        streamIDs.append(stream)
        payloads[type] = payload
        orderedPayloads.append((type, payload))
    }

    func orderedPayloads(type: UInt8) -> [Data] {
        lock.lock(); defer { lock.unlock() }
        return orderedPayloads.filter { $0.type == type }.map(\.payload)
    }

    func inputType(_ type: UInt8) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return types.contains(type)
    }

    func payload(_ type: UInt8) -> Data? {
        lock.lock(); defer { lock.unlock() }
        return payloads[type]
    }
}

@MainActor
private final class ScratchFrameSource: TerminalFrameSource {
    var frame: TerminalFrame
    init(frame: TerminalFrame) { self.frame = frame }
    func acquireFrame() -> TerminalFrame? { frame }
    func releaseFrame() {}
}
