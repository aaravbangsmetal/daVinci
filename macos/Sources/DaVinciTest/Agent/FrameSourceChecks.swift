import AppKit
import CoreGraphics
import CoreImage
import CoreVideo
@testable import DaVinciKit
import Foundation

/// P21.4: the change gate, the luma thumbnail, frame mapping, the JPEG
/// encoder, the capture filter planner, the frame source and the permissions
/// page.
@MainActor
enum FrameSourceChecks {
    static func run(_ check: (String, Bool) -> Void) {
        gateChecks(check)
        lumaChecks(check)
        mappingChecks(check)
        encoderChecks(check)
        plannerChecks(check)
        sourceChecks(check)
        idleAndLatencyChecks(check)
        permissionChecks(check)
        permissionModelChecks(check)
    }

    // MARK: - Helpers

    private final class Box<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var value: T?

        func set(_ value: T) {
            lock.lock()
            self.value = value
            lock.unlock()
        }

        func get() -> T? {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
    }

    private static func thumbnail(fill: UInt8, changed: [(Int, Int, UInt8)] = []) -> [UInt8] {
        let edge = MacFrameGate.thumbnailEdge
        var cells = [UInt8](repeating: fill, count: edge * edge)
        for (x, y, value) in changed where x >= 0 && y >= 0 && x < edge && y < edge {
            cells[y * edge + x] = value
        }
        return cells
    }

    private static func makeImage(
        width: Int,
        height: Int,
        fill: (Int, Int) -> (UInt8, UInt8, UInt8)
    ) -> CGImage? {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let (r, g, b) = fill(x, y)
                let offset = (y * width + x) * 4
                bytes[offset] = r
                bytes[offset + 1] = g
                bytes[offset + 2] = b
                bytes[offset + 3] = 255
            }
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }

    private static func makePixelBuffer(width: Int, height: Int, shade: UInt8) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        let attributes: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [:]]
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            attributes as CFDictionary,
            &buffer
        )
        guard status == kCVReturnSuccess, let buffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let pointer = base.assumingMemoryBound(to: UInt8.self)
        let row = CVPixelBufferGetBytesPerRow(buffer)
        for y in 0..<height {
            for x in 0..<width {
                let offset = y * row + x * 4
                pointer[offset] = shade
                pointer[offset + 1] = shade
                pointer[offset + 2] = shade
                pointer[offset + 3] = 255
            }
        }
        return buffer
    }

    private static func frame(sequence: UInt64) -> MacFrame {
        MacFrame(
            sequence: sequence,
            timestamp: Double(sequence),
            imageData: Data([0xFF, 0xD8, 0xFF]),
            pixelSize: CGSize(width: 640, height: 320),
            changedRect: CGRect(x: 0, y: 0, width: 640, height: 320),
            mapping: .identity(size: CGSize(width: 640, height: 320))
        )
    }

    // MARK: - Change gate

    private static func gateChecks(_ check: (String, Bool) -> Void) {
        let size = CGSize(width: 320, height: 320)
        var gate = MacFrameGate()
        let first = gate.evaluate(statusComplete: true, thumbnail: thumbnail(fill: 40), frameSize: size)
        check(
            "capture: the first complete frame is sent with the full rect",
            first == .send(changedRect: CGRect(x: 0, y: 0, width: 320, height: 320), changedFraction: 1)
        )
        let same = gate.evaluate(statusComplete: true, thumbnail: thumbnail(fill: 40), frameSize: size)
        check(
            "capture: an identical thumbnail is skipped",
            same == .skip
        )
        var belowThreshold: [(Int, Int, UInt8)] = []
        for index in 0..<10 {
            belowThreshold.append((index % 5, index / 5, 200))
        }
        let tiny = gate.evaluate(statusComplete: true, thumbnail: thumbnail(fill: 40, changed: belowThreshold), frameSize: size)
        check(
            "capture: a difference under 1% of the 32×32 cells is skipped",
            tiny == .skip
        )

        let previousShade = thumbnail(fill: 40)
        var aboveThreshold: [(Int, Int, UInt8)] = []
        for index in 0..<12 {
            aboveThreshold.append((2 + index % 4, 4 + index / 4, 200))
        }
        let changedThumb = thumbnail(fill: 40, changed: aboveThreshold)
        let change = gate.evaluate(statusComplete: true, thumbnail: changedThumb, frameSize: size)
        let expectedRect = CGRect(x: 20, y: 40, width: 40, height: 30)
        check(
            "capture: 12 changed cells (1.17%) send the frame with their bounding rect",
            change == .send(changedRect: expectedRect, changedFraction: 12.0 / 1024.0)
        )

        var freshGate = MacFrameGate()
        _ = freshGate.evaluate(statusComplete: true, thumbnail: thumbnail(fill: 40), frameSize: size)
        let incomplete = freshGate.evaluate(statusComplete: false, thumbnail: thumbnail(fill: 220), frameSize: size)
        check(
            "capture: a frame whose status is not complete is skipped and does not update the gate",
            incomplete == .skip && freshGate.lastThumbnail == thumbnail(fill: 40)
        )

        // A skipped small change still diffs against the last sent frame.
        var smallGate = MacFrameGate()
        _ = smallGate.evaluate(statusComplete: true, thumbnail: thumbnail(fill: 40), frameSize: size)
        _ = smallGate.evaluate(statusComplete: true, thumbnail: thumbnail(fill: 40, changed: Array(belowThreshold.prefix(5))), frameSize: size)
        let stillSmall = smallGate.evaluate(statusComplete: true, thumbnail: thumbnail(fill: 40, changed: belowThreshold), frameSize: size)
        check(
            "capture: diffs compare against the last sent thumbnail",
            stillSmall == .skip && smallGate.lastThumbnail == thumbnail(fill: 40)
        )
        check(
            "capture: the last sent thumbnail is kept after a change",
            gate.lastThumbnail == changedThumb && previousShade.count == 1024
        )
        _ = changedThumb
    }

    // MARK: - Luma

    private static func lumaChecks(_ check: (String, Bool) -> Void) {
        let edge = MacFrameGate.thumbnailEdge
        let black = [UInt8](repeating: 0, count: 64 * 64 * 4)
        let blackLuma = MacLumaThumbnail.luma(fromRGBA: black, width: 64, height: 64)
        check(
            "capture: a black RGBA image has an all-zero 32×32 thumbnail",
            blackLuma?.count == edge * edge && blackLuma?.allSatisfy { $0 == 0 } == true
        )
        var half = [UInt8](repeating: 0, count: 64 * 64 * 4)
        for y in 0..<64 {
            for x in 32..<64 {
                let offset = (y * 64 + x) * 4
                half[offset] = 255
                half[offset + 1] = 255
                half[offset + 2] = 255
                half[offset + 3] = 255
            }
        }
        let halfLuma = MacLumaThumbnail.luma(fromRGBA: half, width: 64, height: 64)
        check(
            "capture: the left cells are dark and the right cells bright",
            halfLuma?[16 * edge + 4] == 0 && halfLuma?[16 * edge + 28] == 255
        )

        if let image = makeImage(width: 64, height: 64, fill: { _, _ in (255, 255, 255) }),
           let imageLuma = MacLumaThumbnail.luma(from: image) {
            check(
                "capture: a white CGImage averages to 255 in every cell",
                imageLuma.count == edge * edge && imageLuma.allSatisfy { $0 >= 250 }
            )
        } else {
            check("capture: a white CGImage averages to 255 in every cell", false)
        }

        if let buffer = makePixelBuffer(width: 128, height: 64, shade: 128),
           let bufferLuma = MacLumaThumbnail.luma(from: buffer) {
            check(
                "capture: a BGRA pixel buffer produces the 32×32 thumbnail",
                bufferLuma.count == edge * edge && bufferLuma.allSatisfy { abs(Int($0) - 128) <= 1 }
            )
        } else {
            check("capture: a BGRA pixel buffer produces the 32×32 thumbnail", false)
        }
    }

    // MARK: - Mapping

    private static func mappingChecks(_ check: (String, Bool) -> Void) {
        let mapping = MacFrameMapping(
            frameSize: CGSize(width: 640, height: 320),
            contentRect: CGRect(x: 100, y: 50, width: 1280, height: 640)
        )
        check(
            "capture: a 2× display maps frame pixels to points at half scale",
            mapping.screenPoint(fromFramePoint: CGPoint(x: 40, y: 20)) == CGPoint(x: 180, y: 90)
                && mapping.framePoint(fromScreenPoint: CGPoint(x: 180, y: 90)) == CGPoint(x: 40, y: 20)
                && mapping.pixelScale == CGSize(width: 0.5, height: 0.5)
        )
        let screenRect = mapping.screenRect(fromFrameRect: CGRect(x: 10, y: 20, width: 100, height: 60))
        check(
            "capture: rects convert both ways with the display origin and scale",
            screenRect == CGRect(x: 120, y: 90, width: 200, height: 120)
                && mapping.frameRect(fromScreenRect: screenRect) == CGRect(x: 10, y: 20, width: 100, height: 60)
        )
        let retina = MacFrameMapping(
            frameSize: CGSize(width: 1280, height: 720),
            contentRect: CGRect(x: -1440, y: 0, width: 1280, height: 720)
        )
        let oneX = MacFrameMapping(
            frameSize: CGSize(width: 1280, height: 720),
            contentRect: CGRect(x: 0, y: 0, width: 1280, height: 720)
        )
        check(
            "capture: a second display's negative origins and 1× scale are honoured",
            retina.screenPoint(fromFramePoint: CGPoint(x: 640, y: 360)) == CGPoint(x: -800, y: 360)
                && oneX.screenPoint(fromFramePoint: CGPoint(x: 640, y: 360)) == CGPoint(x: 640, y: 360)
                && retina.pixelScale == CGSize(width: 1, height: 1)
        )
    }

    // MARK: - Encoder

    private static func encoderChecks(_ check: (String, Bool) -> Void) {
        let encoder = MacFrameEncoder()
        if let large = makePixelBuffer(width: 2560, height: 1440, shade: 110),
           let output = encoder.encode(large) {
            let magic = Array(output.data.prefix(2))
            check(
                "capture: a 2560×1440 frame is scaled to a longest edge of 1280 and encoded as JPEG",
                output.pixelSize == CGSize(width: 1280, height: 720)
                    && magic == [0xFF, 0xD8]
                    && output.data.count > 1_000
                    && output.data.count < 2_000_000
            )
        } else {
            check("capture: a 2560×1440 frame is scaled to a longest edge of 1280 and encoded as JPEG", false)
        }
        if let small = makePixelBuffer(width: 640, height: 360, shade: 200),
           let output = encoder.encode(small) {
            check(
                "capture: a frame smaller than 1280 is not upscaled",
                output.pixelSize == CGSize(width: 640, height: 360)
                    && Array(output.data.prefix(2)) == [0xFF, 0xD8]
            )
        } else {
            check("capture: a frame smaller than 1280 is not upscaled", false)
        }
    }

    // MARK: - Capture planner

    private static func plannerChecks(_ check: (String, Bool) -> Void) {
        let daVinciPID: pid_t = 999
        let targetPID: pid_t = 100
        let windows: [MacShareableWindow] = [
            .init(windowID: 1, pid: targetPID),
            .init(windowID: 2, pid: targetPID),
            .init(windowID: 3, pid: 200),
            .init(windowID: 4, pid: daVinciPID),
            .init(windowID: 5, pid: daVinciPID),
        ]
        let appPlan = MacCapturePlanner.plan(mode: .targetApp(pid: targetPID), windows: windows, daVinciPID: daVinciPID)
        check(
            "capture: target-app mode includes only the target app's windows and excludes daVinci's",
            appPlan.includes == [1, 2] && appPlan.excludes == [4, 5] && !appPlan.wholeDisplay
        )
        let displayPlan = MacCapturePlanner.plan(mode: .wholeDisplay, windows: windows, daVinciPID: daVinciPID)
        check(
            "capture: whole-display mode excludes daVinci's own windows",
            displayPlan.includes.isEmpty && displayPlan.excludes == [4, 5] && displayPlan.wholeDisplay
        )
        let selfPlan = MacCapturePlanner.plan(mode: .targetApp(pid: daVinciPID), windows: windows, daVinciPID: daVinciPID)
        check(
            "capture: daVinci can never be the included target app",
            selfPlan.includes.isEmpty && selfPlan.excludes == [4, 5]
        )
        let companion = MacShareableWindow(windowID: 4, pid: daVinciPID)
        let askPanel = MacShareableWindow(windowID: 5, pid: daVinciPID)
        for plan in [appPlan, displayPlan, selfPlan] {
            check(
                "capture: the companion and Ask panel are never included in a frame",
                !plan.includes.contains(companion.windowID) && !plan.includes.contains(askPanel.windowID)
            )
        }
    }

    // MARK: - Frame source

    private static func sourceChecks(_ check: (String, Bool) -> Void) {
        let source = MacFrameSource()
        source.publish(frame(sequence: 1))
        let immediate = waitAsync { await source.latestCaptured(after: nil, timeout: .milliseconds(20)) } ?? nil
        check(
            "capture: latest(after: nil) returns the newest frame",
            immediate?.sequence == 1 && source.latestFrame?.sequence == 1
        )

        let timedOut = waitAsync { await source.latestCaptured(after: 1, timeout: .milliseconds(60)) } ?? nil
        check(
            "capture: latest(after:) waits and returns nil when no frame changes in time",
            timedOut == nil
        )

        let semaphore = DispatchSemaphore(value: 0)
        let box = Box<MacFrame?>()
        Task.detached {
            let frame = await source.latestCaptured(after: 1, timeout: .seconds(1))
            box.set(frame)
            semaphore.signal()
        }
        Thread.sleep(forTimeInterval: 0.03)
        source.publish(frame(sequence: 2))
        let woke = semaphore.wait(timeout: .now() + 2) == .success
        check(
            "capture: latest(after:) returns the next changed frame as soon as it is published",
            woke && (box.get() ?? nil)?.sequence == 2
        )
        let older = waitAsync { await source.latestCaptured(after: 1, timeout: .milliseconds(20)) } ?? nil
        check(
            "capture: latest(after: 1) returns the newest frame with a higher sequence",
            older?.sequence == 2
        )

        let cancelSemaphore = DispatchSemaphore(value: 0)
        let cancelBox = Box<MacFrame?>()
        let task = Task.detached {
            let frame = await source.latestCaptured(after: 2, timeout: .seconds(5))
            cancelBox.set(frame)
            cancelSemaphore.signal()
        }
        Thread.sleep(forTimeInterval: 0.03)
        let cancelStart = ProcessInfo.processInfo.systemUptime
        task.cancel()
        let cancelled = cancelSemaphore.wait(timeout: .now() + 1) == .success
        let cancelElapsed = ProcessInfo.processInfo.systemUptime - cancelStart
        check(
            "capture: a cancelled waiter returns nil promptly",
            cancelled && (cancelBox.get() ?? nil) == nil && cancelElapsed < 0.5
        )

        let mapped = MacFrame(
            sequence: 10,
            timestamp: 1234,
            imageData: Data([1, 2, 3]),
            pixelSize: CGSize(width: 640, height: 320),
            changedRect: CGRect(x: 1, y: 2, width: 3, height: 4),
            mapping: MacFrameMapping(
                frameSize: CGSize(width: 640, height: 320),
                contentRect: CGRect(x: 10, y: 20, width: 320, height: 160)
            )
        )
        let protocolSource = MacFrameSource()
        protocolSource.publish(mapped)
        let viaProtocol = waitAsync {
            await (protocolSource as any FrameSource).latest(after: nil, timeout: .milliseconds(30))
        } ?? nil
        check(
            "capture: conforms to FrameSource with the frame mapping as origin and scale",
            viaProtocol?.sequence == 10
                && viaProtocol?.data == mapped.imageData
                && viaProtocol?.changedRect == mapped.changedRect
                && viaProtocol?.mapping.origin == CGPoint(x: 10, y: 20)
                && viaProtocol?.mapping.scale == 2
        )
    }

    // MARK: - Idle and latency

    private static func idleAndLatencyChecks(_ check: (String, Bool) -> Void) {
        let size = CGSize(width: 1280, height: 720)
        var gate = MacFrameGate()
        let idleThumb = thumbnail(fill: 90)
        _ = gate.evaluate(statusComplete: true, thumbnail: idleThumb, frameSize: size)
        var sent = 0
        for _ in 0..<40 {
            if case .send = gate.evaluate(statusComplete: true, thumbnail: idleThumb, frameSize: size) {
                sent += 1
            }
        }
        check(
            "capture: an idle screen sends 0 frames in 10 s (40 ticks at 0.25 s after the first)",
            sent == 0
        )

        guard let darkBuffer = makePixelBuffer(width: 1280, height: 720, shade: 30),
              let brightBuffer = makePixelBuffer(width: 1280, height: 720, shade: 220) else {
            check("capture: a change is ready in ≤ 25 ms p95", false)
            return
        }
        let encoder = MacFrameEncoder()
        var latencyGate = MacFrameGate()
        var times: [Double] = []
        _ = encoder.encode(darkBuffer)
        _ = latencyGate.evaluate(statusComplete: true, thumbnail: MacLumaThumbnail.luma(from: darkBuffer) ?? [], frameSize: size)
        for iteration in 0..<30 {
            let buffer = iteration % 2 == 0 ? brightBuffer : darkBuffer
            let start = ProcessInfo.processInfo.systemUptime
            guard let thumb = MacLumaThumbnail.luma(from: buffer) else { continue }
            let decision = latencyGate.evaluate(statusComplete: true, thumbnail: thumb, frameSize: size)
            if case .send = decision {
                _ = encoder.encode(buffer)
            }
            times.append(ProcessInfo.processInfo.systemUptime - start)
        }
        let sorted = times.sorted()
        let p95 = sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, Int(Double(sorted.count - 1) * 0.95))]
        print(String(format: "capture: thumbnail+gate+JPEG p95 %.2f ms over %d changed 1280×720 frames", p95 * 1000, times.count))
        check(
            "capture: a change is ready in ≤ 25 ms p95",
            times.count == 30 && p95 <= 0.025
        )
    }

    // MARK: - Permissions

    private static func permissionChecks(_ check: (String, Bool) -> Void) {
        let kinds = MacPermissionKind.allCases
        check(
            "permissions: there are rows for Screen Recording, Accessibility and Microphone",
            kinds.count == 3
                && kinds.contains(.screenRecording)
                && kinds.contains(.accessibility)
                && kinds.contains(.microphone)
        )
        check(
            "permissions: every row has a title, a one-line reason and a System Settings pane",
            kinds.allSatisfy { !$0.title.isEmpty && !$0.reason.isEmpty && $0.reason.contains("\n") == false }
                && Set(kinds.compactMap { $0.settingsURL?.absoluteString }).count == 3
                && kinds.allSatisfy { $0.settingsURL?.absoluteString.contains("x-apple.systempreferences:com.apple.preference.security?Privacy_") == true }
        )
        check(
            "permissions: state labels are plain words",
            MacPermissionState.granted.label == "Allowed"
                && MacPermissionState.denied.label == "Off"
                && MacPermissionState.notDetermined.label == "Not asked"
        )
    }

    private final class FakeProbe: MacPermissionProbing, @unchecked Sendable {
        private let lock = NSLock()
        private var states: [MacPermissionKind: MacPermissionState]
        private(set) var requests: [MacPermissionKind] = []

        init(states: [MacPermissionKind: MacPermissionState]) {
            self.states = states
        }

        func state(of kind: MacPermissionKind) -> MacPermissionState {
            lock.lock()
            defer { lock.unlock() }
            return states[kind] ?? .notDetermined
        }

        func request(_ kind: MacPermissionKind) async -> MacPermissionState {
            record(kind)
        }

        private func record(_ kind: MacPermissionKind) -> MacPermissionState {
            lock.lock()
            defer { lock.unlock() }
            requests.append(kind)
            states[kind] = .granted
            return .granted
        }

        var requested: [MacPermissionKind] {
            lock.lock()
            defer { lock.unlock() }
            return requests
        }
    }

    private static func permissionModelChecks(_ check: (String, Bool) -> Void) {
        let probe = FakeProbe(states: [
            .screenRecording: .denied,
            .accessibility: .notDetermined,
            .microphone: .notDetermined,
        ])
        var opened: [URL] = []
        let model = MacPermissionsModel(probe: probe) { url in
            opened.append(url)
        }
        model.refresh()
        check(
            "permissions: the model reads live state without asking for anything",
            model.state(for: .screenRecording) == .denied
                && model.state(for: .accessibility) == .notDetermined
                && probe.requested.isEmpty
        )
        for kind in MacPermissionKind.allCases {
            model.openSystemSettings(for: kind)
        }
        check(
            "permissions: each row's button opens its own System Settings pane",
            opened.count == 3 && opened == MacPermissionKind.allCases.compactMap(\.settingsURL)
        )

        // Nothing is requested while Whole Mac is off.
        let semaphore = DispatchSemaphore(value: 0)
        Task { @MainActor in
            await model.requestMissingIfEnabled(wholeMac: false)
            semaphore.signal()
        }
        _ = pump(semaphore, timeout: 5)
        check(
            "permissions: nothing is requested before Whole Mac is on",
            probe.requested.isEmpty
        )

        let onSemaphore = DispatchSemaphore(value: 0)
        Task { @MainActor in
            await model.requestMissingIfEnabled(wholeMac: true)
            onSemaphore.signal()
        }
        _ = pump(onSemaphore, timeout: 5)
        check(
            "permissions: turning Whole Mac on requests only the missing permissions",
            Set(probe.requested) == [.accessibility, .microphone]
                && model.state(for: .accessibility) == .granted
                && model.state(for: .microphone) == .granted
        )

        let path = NSTemporaryDirectory() + "davinci-permissions-\(UUID().uuidString).conf"
        try? "ask.wholeMac = \"background\"\n".write(toFile: path, atomically: true, encoding: .utf8)
        setenv("DAVINCI_CONFIG", path, 1)
        let on = MacPermissionsConfig.wholeMacEnabled()
        try? "ask.wholeMac = \"off\"\n".write(toFile: path, atomically: true, encoding: .utf8)
        let off = MacPermissionsConfig.wholeMacEnabled()
        unsetenv("DAVINCI_CONFIG")
        try? FileManager.default.removeItem(atPath: path)
        check(
            "permissions: Whole Mac state is read from the config file",
            on && !off
        )
    }

    private static func waitAsync<T: Sendable>(_ work: @escaping @Sendable () async -> T) -> T? {
        let semaphore = DispatchSemaphore(value: 0)
        let box = Box<T>()
        Task.detached {
            box.set(await work())
            semaphore.signal()
        }
        _ = semaphore.wait(timeout: .now() + 5)
        return box.get()
    }

    private static func pump(_ semaphore: DispatchSemaphore, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if semaphore.wait(timeout: .now()) == .success { return true }
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
        return false
    }
}
