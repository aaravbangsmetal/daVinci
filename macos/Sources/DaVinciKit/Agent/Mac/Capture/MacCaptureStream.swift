import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import ScreenCaptureKit

public enum MacCaptureMode: Equatable, Sendable {
    /// Only the target app's windows, with daVinci's own windows excepted.
    case targetApp(pid: pid_t)
    /// The whole display, with daVinci's own windows excepted.
    case wholeDisplay
}

public struct MacShareableWindow: Equatable, Sendable {
    public let windowID: CGWindowID
    public let pid: pid_t

    public init(windowID: CGWindowID, pid: pid_t) {
        self.windowID = windowID
        self.pid = pid
    }
}

public struct MacCaptureFilterPlan: Equatable, Sendable {
    public let includes: [CGWindowID]
    public let excludes: [CGWindowID]
    public let wholeDisplay: Bool

    public init(includes: [CGWindowID], excludes: [CGWindowID], wholeDisplay: Bool) {
        self.includes = includes
        self.excludes = excludes
        self.wholeDisplay = wholeDisplay
    }
}

/// Picks what a capture may include. daVinci's own windows are always
/// excluded, so the Ask panel, its companion and its cards never enter a
/// frame even when the whole display is captured.
public enum MacCapturePlanner {
    public static func plan(
        mode: MacCaptureMode,
        windows: [MacShareableWindow],
        daVinciPID: pid_t
    ) -> MacCaptureFilterPlan {
        let own = windows.filter { $0.pid == daVinciPID }.map(\.windowID)
        switch mode {
        case .targetApp(let pid):
            guard pid != daVinciPID else {
                return MacCaptureFilterPlan(includes: [], excludes: own, wholeDisplay: false)
            }
            let target = windows.filter { $0.pid == pid }.map(\.windowID)
            return MacCaptureFilterPlan(includes: target, excludes: own, wholeDisplay: false)
        case .wholeDisplay:
            return MacCaptureFilterPlan(includes: [], excludes: own, wholeDisplay: true)
        }
    }
}

public enum MacCaptureError: Error, Equatable, Sendable {
    case noDisplay
    case noWindows
    case notRunning
}

/// Runs the change-gated ScreenCaptureKit stream: 4 frames per second at
/// most, scaled to a longest edge of 1280, JPEG at quality 0.7, and only a
/// frame whose content actually changed is published to `MacFrameSource`.
@available(macOS 14.0, *)
public final class MacCaptureStream: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    /// 0.25 s between frames.
    public static let frameInterval = CMTime(value: 1, timescale: 4)

    private let encoder = MacFrameEncoder()
    private let queue = DispatchQueue(label: "davinci.mac.capture")
    private let source: MacFrameSource
    private let lock = NSLock()
    private var state = State()

    private struct State {
        var stream: SCStream?
        var mapping: MacFrameMapping?
        var gate = MacFrameGate()
        var sequence: UInt64 = 0
        var running = false
    }

    public init(source: MacFrameSource = .shared) {
        self.source = source
        super.init()
    }

    private func withState<T>(_ body: (inout State) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(&state)
    }

    public var isRunning: Bool {
        withState { $0.running }
    }

    public func start(mode: MacCaptureMode) async throws {
        await stop()
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let display = content.displays.first else { throw MacCaptureError.noDisplay }
        let ownPID = getpid()
        let ownBundle = Bundle.main.bundleIdentifier
        let ownWindows = content.windows.filter { window in
            guard let app = window.owningApplication else { return false }
            if app.processID == ownPID { return true }
            if let ownBundle, app.bundleIdentifier == ownBundle { return true }
            return false
        }

        let filter: SCContentFilter
        switch mode {
        case .targetApp(let pid):
            guard pid != ownPID else { throw MacCaptureError.noWindows }
            let windows = content.windows.filter { window in
                guard let app = window.owningApplication else { return false }
                return app.processID == pid
            }
            guard !windows.isEmpty else { throw MacCaptureError.noWindows }
            if let app = content.applications.first(where: { $0.processID == pid }) {
                filter = SCContentFilter(
                    display: display,
                    including: [app],
                    exceptingWindows: ownWindows
                )
            } else {
                filter = SCContentFilter(display: display, including: windows)
            }
        case .wholeDisplay:
            filter = SCContentFilter(display: display, excludingWindows: ownWindows)
        }

        let configuration = makeConfiguration(for: filter)
        let contentRect = filter.contentRect
        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        let outputSize = CGSize(width: configuration.width, height: configuration.height)
        withState { state in
            state.mapping = MacFrameMapping(frameSize: outputSize, contentRect: contentRect)
            state.gate.reset()
            state.sequence = 0
        }
        try await stream.startCapture()
        withState { state in
            state.stream = stream
            state.running = true
        }
    }

    public func stop() async {
        let stream = withState { state -> SCStream? in
            let current = state.stream
            state.stream = nil
            state.running = false
            return current
        }
        guard let stream else { return }
        try? stream.removeStreamOutput(self, type: .screen)
        try? await stream.stopCapture()
    }

    public func makeConfiguration(for filter: SCContentFilter) -> SCStreamConfiguration {
        let configuration = SCStreamConfiguration()
        configuration.minimumFrameInterval = Self.frameInterval
        let points = filter.contentRect.size
        let pointScale = CGFloat(max(1, filter.pointPixelScale))
        let nativeWidth = max(points.width * pointScale, 1)
        let nativeHeight = max(points.height * pointScale, 1)
        let longest = max(nativeWidth, nativeHeight)
        let factor = longest > CGFloat(MacFrameEncoder.maxEdge) ? CGFloat(MacFrameEncoder.maxEdge) / longest : 1
        configuration.width = max(1, Int((nativeWidth * factor).rounded()))
        configuration.height = max(1, Int((nativeHeight * factor).rounded()))
        configuration.scalesToFit = true
        configuration.preservesAspectRatio = true
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.showsCursor = false
        configuration.capturesAudio = false
        configuration.queueDepth = 3
        return configuration
    }

    public func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen else { return }
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let attachment = attachments.first else {
            return
        }
        let rawStatus: Int?
        if let number = attachment[.status] as? NSNumber {
            rawStatus = number.intValue
        } else {
            rawStatus = attachment[.status] as? Int
        }
        guard let rawStatus, let status = SCFrameStatus(rawValue: rawStatus) else { return }
        guard status == .complete else { return }
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        guard let thumbnail = MacLumaThumbnail.luma(from: pixelBuffer) else { return }
        let pixelSize = CGSize(
            width: CVPixelBufferGetWidth(pixelBuffer),
            height: CVPixelBufferGetHeight(pixelBuffer)
        )
        let decision = withState { state in
            state.gate.evaluate(statusComplete: true, thumbnail: thumbnail, frameSize: pixelSize)
        }
        guard case .send(let changedRect, _) = decision else { return }
        guard let encoded = encoder.encode(pixelBuffer) else { return }
        let frame: MacFrame? = withState { state in
            guard state.running else { return nil }
            state.sequence += 1
            let mapping = MacFrameMapping(
                frameSize: pixelSize,
                contentRect: state.mapping?.contentRect ?? CGRect(origin: .zero, size: pixelSize)
            )
            return MacFrame(
                sequence: state.sequence,
                timestamp: Date().timeIntervalSince1970,
                imageData: encoded.data,
                pixelSize: pixelSize,
                changedRect: changedRect,
                mapping: mapping
            )
        }
        if let frame {
            source.publish(frame)
        }
    }

    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        withState { state in
            state.running = false
            state.stream = nil
            state.gate.reset()
        }
    }
}
