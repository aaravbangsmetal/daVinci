import AppKit
import CoreGraphics
import Foundation

/// Wheel routing, the no-scrollbar contract and the resize path of the grid.
@MainActor
enum ScrollChecks {
    static func run(_ check: (String, Bool, String) -> Void) {
        wheelChecks(check)
        reportingChecks(check)
        resizeChecks(check)
        noScrollbarChecks(check)
    }

    private static func wheelChecks(_ check: (String, Bool, String) -> Void) {
        let renderer = CoreTextTerminalRenderer()
        let bounds = CGRect(
            x: 0,
            y: 0,
            width: 8 * renderer.metrics.cellWidth,
            height: 3 * renderer.metrics.cellHeight
        )
        let view = TerminalView(frame: bounds, renderer: renderer)
        var received: [Double] = []
        view.scrollLinesHandler = { received.append($0) }

        if let wheel = wheelEvent(lines: 3) {
            view.scrollWheel(with: wheel)
        } else {
            check("scroll: a line wheel event exists", false, "")
        }
        check("scroll: a wheel notch moves whole lines", received == [3], "got \(received)")

        received.removeAll()
        // Sub-line trackpad steps add up to whole lines. The fraction stays
        // across events, so slow momentum never stalls.
        let cellHeight = Double(renderer.metrics.cellHeight)
        let pixelStep = Int32((cellHeight * 0.3).rounded())
        let step = Double(pixelStep) / cellHeight
        var accumulated = 0.0
        var expected: [Double] = []
        for _ in 0..<4 {
            accumulated += step
            let whole = accumulated.rounded(.towardZero)
            if whole != 0 { expected.append(whole) }
            accumulated -= whole
        }
        for _ in 0..<4 {
            if let wheel = preciseWheelEvent(points: pixelStep) {
                view.scrollWheel(with: wheel)
            }
        }
        check(
            "scroll: precise deltas accumulate into a line",
            received == expected,
            "got \(received) want \(expected)"
        )

        // Three more steps must use the remainder from the first four.
        for _ in 0..<3 {
            accumulated += step
            let whole = accumulated.rounded(.towardZero)
            if whole != 0 { expected.append(whole) }
            accumulated -= whole
        }
        for _ in 0..<3 {
            if let wheel = preciseWheelEvent(points: pixelStep) {
                view.scrollWheel(with: wheel)
            }
        }
        check(
            "scroll: the precise remainder carries into the next step",
            received == expected,
            "got \(received) want \(expected)"
        )

        let down = TerminalView(frame: bounds, renderer: renderer)
        var downLines: [Double] = []
        down.scrollLinesHandler = { downLines.append($0) }
        if let wheel = wheelEvent(lines: -2) {
            down.scrollWheel(with: wheel)
        }
        check(
            "scroll: a wheel notch down moves toward live",
            downLines == [-2],
            "got \(downLines)"
        )
    }

    private static func reportingChecks(_ check: (String, Bool, String) -> Void) {
        let renderer = CoreTextTerminalRenderer()
        let bounds = CGRect(
            x: 0,
            y: 0,
            width: 8 * renderer.metrics.cellWidth,
            height: 3 * renderer.metrics.cellHeight
        )
        let view = TerminalView(frame: bounds, renderer: renderer)
        var received: [Double] = []
        view.scrollLinesHandler = { received.append($0) }

        view.mouseReportingEnabled = true
        if let wheel = wheelEvent(lines: 4) {
            view.scrollWheel(with: wheel)
        }
        check(
            "scroll: program mouse reporting keeps the wheel",
            received.isEmpty,
            "got \(received)"
        )

        view.mouseReportingEnabled = false
        if let wheel = wheelEvent(lines: 1) {
            view.scrollWheel(with: wheel)
        }
        check(
            "scroll: local history resumes without mouse reporting",
            received == [1],
            "got \(received)"
        )

        received.removeAll()
        view.scrollsHistory = false
        if let wheel = wheelEvent(lines: 2) {
            view.scrollWheel(with: wheel)
        }
        check(
            "scroll: a screen without history keeps the wheel",
            received.isEmpty,
            "got \(received)"
        )
        view.scrollsHistory = true
    }

    private static func resizeChecks(_ check: (String, Bool, String) -> Void) {
        let renderer = CoreTextTerminalRenderer()
        let metrics = renderer.metrics
        let start = CGRect(
            x: 0,
            y: 0,
            width: 8 * metrics.cellWidth,
            height: 2 * metrics.cellHeight
        )
        let view = TerminalView(frame: start, renderer: renderer)
        let source = ScratchSource(
            frame: TerminalFrame(
                columns: 8,
                rows: 2,
                screenRows: [TerminalRow(text: "top"), TerminalRow(text: "live")]
            )
        )
        view.frameSource = source
        draw(view)
        check(
            "resize: the start grid fits its bounds",
            view.lastPlan?.bounds == view.bounds,
            "plan \(String(describing: view.lastPlan?.bounds)) bounds \(view.bounds)"
        )

        view.setFrameSize(
            CGSize(width: start.width, height: 4 * metrics.cellHeight)
        )
        check(
            "resize: a new frame size invalidates the grid",
            view.renderGate.pending,
            ""
        )

        // The daemon answers the reported size with a frame at the new row
        // count, and the next pass plans it against the new bounds.
        source.frame = TerminalFrame(
            columns: 8,
            rows: 4,
            screenRows: (0..<4).map { TerminalRow(text: "row \($0)") }
        )
        draw(view)
        let rows = Int(view.bounds.height / metrics.cellHeight)
        check(
            "resize: the re-planned grid fills the new bounds",
            view.lastPlan?.bounds == view.bounds
                && view.lastPlan?.metrics.cellHeight == metrics.cellHeight,
            "rows \(rows)"
        )
        check(
            "resize: the plan covers every new row",
            view.lastPlan?.resolved.rows.count == rows,
            "rows \(String(describing: view.lastPlan?.resolved.rows.count)) want \(rows)"
        )
    }

    /// The grid never draws a scrollbar or any other thumb in its paper.
    private static func noScrollbarChecks(_ check: (String, Bool, String) -> Void) {
        let renderer = CoreTextTerminalRenderer()
        let metrics = renderer.metrics
        let bounds = CGRect(
            x: 0,
            y: 0,
            width: 40 * metrics.cellWidth,
            height: 6 * metrics.cellHeight
        )
        let view = TerminalView(frame: bounds, renderer: renderer)
        // A scrolled viewport is exactly where a thumb used to appear.
        let source = ScratchSource(
            frame: TerminalFrame(
                columns: 40,
                rows: 6,
                history: (0..<20).map { TerminalRow(text: "history \($0)") },
                screenRows: (0..<6).map { TerminalRow(text: "line \($0)") },
                scrollbackOffset: 10
            )
        )
        view.frameSource = source
        guard let pixels = renderPixels(of: view, scale: 2) else {
            check("scrollbar: the scrolled grid renders", false, "")
            return
        }
        let background = view.lastPlan?.background ?? renderer.palette.background
        let width = Int((bounds.width * 2).rounded())
        let height = Int((bounds.height * 2).rounded())
        let samples = 4
        var dirty = 0
        for y in 0..<height {
            for x in max(0, width - 16)..<width {
                let offset = y * width * samples + x * samples
                let r = CGFloat(pixels[offset]) / 255
                let g = CGFloat(pixels[offset + 1]) / 255
                let b = CGFloat(pixels[offset + 2]) / 255
                let distance = abs(r - background.red)
                    + abs(g - background.green)
                    + abs(b - background.blue)
                if distance > 0.1 { dirty += 1 }
            }
        }
        check(
            "scrollbar: a scrolled grid leaves its right edge clean",
            dirty == 0,
            "\(dirty) painted pixels on the right edge"
        )
    }

    private static func draw(_ view: TerminalView) {
        _ = renderPixels(of: view, scale: 1)
    }

    private static func renderPixels(of view: TerminalView, scale: CGFloat) -> [UInt8]? {
        guard !view.bounds.isEmpty else { return nil }
        let width = max(1, Int((view.bounds.width * scale).rounded()))
        let height = max(1, Int((view.bounds.height * scale).rounded()))
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue
            | CGBitmapInfo.byteOrder32Little.rawValue
        let created: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            ) else { return false }
            context.scaleBy(x: scale, y: scale)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            view.draw(view.bounds)
            NSGraphicsContext.restoreGraphicsState()
            return true
        }
        return created ? pixels : nil
    }

    private static func wheelEvent(lines: Int32) -> NSEvent? {
        guard let event = CGEvent(
            scrollWheelEvent2Source: nil,
            units: .line,
            wheelCount: 1,
            wheel1: lines,
            wheel2: 0,
            wheel3: 0
        ) else { return nil }
        return NSEvent(cgEvent: event)
    }

    private static func preciseWheelEvent(points: Int32) -> NSEvent? {
        guard let event = CGEvent(
            scrollWheelEvent2Source: nil,
            units: .pixel,
            wheelCount: 1,
            wheel1: points,
            wheel2: 0,
            wheel3: 0
        ) else { return nil }
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        event.setIntegerValueField(
            .scrollWheelEventPointDeltaAxis1,
            value: Int64(points)
        )
        return NSEvent(cgEvent: event)
    }
}

@MainActor
private final class ScratchSource: TerminalFrameSource {
    var frame: TerminalFrame

    init(frame: TerminalFrame) {
        self.frame = frame
    }

    func acquireFrame() -> TerminalFrame? { frame }
    func releaseFrame() {}
}
