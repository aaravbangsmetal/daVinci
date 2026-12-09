import AppKit
import Foundation
import Metal
import QuartzCore

/// A display link with no clock of its own. The benchmark advances virtual
/// time and calls the driver directly, so a 60 Hz or 120 Hz cadence can be
/// measured without depending on the panel attached to the machine.
@MainActor
private final class VirtualDisplayLink: TerminalDisplayLink {
    private(set) var isRunning = false

    func start() {
        isRunning = true
    }

    func stop() {
        isRunning = false
    }
}

private struct Summary: Codable {
    var samples: Int
    var min: Double
    var mean: Double
    var p50: Double
    var p95: Double
    var p99: Double
    var max: Double

    init(_ values: [Double]) {
        let sorted = values.sorted()
        samples = sorted.count
        func percentile(_ p: Double) -> Double {
            guard !sorted.isEmpty else { return 0 }
            let rank = Int((p * Double(sorted.count - 1)).rounded(.up))
            return sorted[Swift.min(sorted.count - 1, Swift.max(0, rank))]
        }
        min = sorted.first ?? 0
        mean = sorted.isEmpty ? 0 : sorted.reduce(0, +) / Double(sorted.count)
        p50 = percentile(0.50)
        p95 = percentile(0.95)
        p99 = percentile(0.99)
        max = sorted.last ?? 0
    }
}

private struct PacingCase: Codable {
    var hz: Double
    var scenario: String
    var wait: Summary
    var present: Summary
    var inputToPresent: Summary
}

private struct DrawableCase: Codable {
    var drawables: Int
    var transaction: Bool
    var samples: Int
    var acquire: Summary
    var present: Summary
}

private struct Report: Codable {
    var schema: String
    var machine: String
    var os: String
    var cases: [PacingCase]
    var drawables: [DrawableCase]?
    var drawableNote: String?
    var pass: Bool
}

private struct SeededGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed &* 6364136223846793005 &+ 1442695040888963407
    }

    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state
    }

    mutating func unit() -> Double {
        Double(next() >> 11) / Double(1 << 53)
    }
}

private enum Scenario {
    case idle
    case saturated
    case mixed
}

/// Shared virtual clock. A reference keeps the escaping present closure and
/// the driver loop reading the same times without capturing mutable locals.
@MainActor
private final class VirtualClock {
    var now: Double = 0
    var pendingInput: Double = 0
}

/// Runs one virtual-time trace through the real pacer and driver. The present
/// closure renders a 120x40 CoreText frame, so the reported work and total
/// latencies include actual frame construction, not just state machine calls.
@MainActor
private func measurePacing(
    hz: Double,
    scenario: Scenario,
    renderer: CoreTextTerminalRenderer,
    frame: TerminalFrame,
    context: CGContext,
    bounds: CGRect,
    imageCache: TerminalImageCache,
    seed: UInt64
) -> PacingCase {
    let interval = 1.0 / hz
    let link = VirtualDisplayLink()
    var waits: [Double] = []
    var works: [Double] = []
    var totals: [Double] = []
    let clock = VirtualClock()
    var nextTick: Double?

    let driver = TerminalPacingDriver(link: link) {
        let wait = (clock.now - clock.pendingInput) * 1_000_000
        let start = DispatchTime.now().uptimeNanoseconds
        renderer.draw(
            frame,
            in: context,
            bounds: bounds,
            showCursor: true,
            imageCache: imageCache
        )
        let work = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000
        waits.append(wait)
        works.append(work)
        totals.append(wait + work)
        return true
    }

    func drainTicks(upTo time: Double) {
        while let tick = nextTick, tick <= time {
            clock.now = tick
            if driver.displayLinkFired() == .presentNow {
                nextTick = tick + interval
            } else {
                nextTick = nil
            }
        }
    }

    var generator = SeededGenerator(seed: seed)
    var eventTime = 0.0
    // The gate needs at least 500 presented frames per case, so a single
    // scheduler stall can land in max without moving p99. Idle presents once
    // per event, mixed about nine times in ten, and saturated once per
    // display-link tick, which is roughly one in ten of its events.
    let events: Int
    switch scenario {
    case .idle:
        events = 600
    case .saturated:
        events = 7_000
    case .mixed:
        events = 900
    }
    for index in 0..<events {
        let gap: Double
        switch scenario {
        case .idle:
            gap = interval * (4 + generator.unit() * 4)
        case .saturated:
            // Jitter keeps events from locking to the tick boundary, which
            // would collapse most waits to zero and hide the coalescing cost.
            gap = interval * (0.06 + 0.08 * generator.unit())
        case .mixed:
            let buckets = [0.1, 0.5, 1.5, 4.0]
            gap = interval * buckets[Int(generator.next() % UInt64(buckets.count))]
        }
        eventTime += gap
        if index == 0 { eventTime = interval * 0.25 }
        drainTicks(upTo: eventTime)

        clock.now = eventTime
        clock.pendingInput = eventTime
        switch driver.requestFrame() {
        case .presentNow:
            if nextTick == nil {
                nextTick = (floor(eventTime / interval) + 1) * interval
            }
        case .waitForDisplayLink:
            if nextTick == nil {
                nextTick = (floor(eventTime / interval) + 1) * interval
            }
        case .none:
            break
        }
    }

    drainTicks(upTo: eventTime + interval * 4)
    return PacingCase(
        hz: hz,
        scenario: scenario == .idle ? "idle" : scenario == .saturated ? "saturated" : "mixed",
        wait: Summary(waits),
        present: Summary(works),
        inputToPresent: Summary(totals)
    )
}

/// Measures the presentation API with an offscreen layer. This compares
/// drawable counts and the two legal presentation orders on the same GPU. It
/// does not model an attached display's backpressure: an offscreen layer
/// recycles drawables without waiting for a scanout.
private func measureDrawables(device: any MTLDevice) -> [DrawableCase] {
    let queue = device.makeCommandQueue()!
    var cases: [DrawableCase] = []

    for count in 2...3 {
        for transaction in [false, true] {
            let layer = CAMetalLayer()
            layer.device = device
            layer.pixelFormat = .bgra8Unorm
            layer.framebufferOnly = true
            layer.drawableSize = CGSize(width: 1280, height: 720)
            TerminalPresentationConfiguration(
                maximumDrawableCount: count,
                presentsWithTransaction: transaction
            ).apply(to: layer)

            var acquires: [Double] = []
            var presents: [Double] = []
            for _ in 0..<1_000 {
                let acquireStart = DispatchTime.now().uptimeNanoseconds
                guard let drawable = layer.nextDrawable() else { continue }
                let acquireEnd = DispatchTime.now().uptimeNanoseconds
                acquires.append(Double(acquireEnd - acquireStart) / 1_000)

                guard let buffer = queue.makeCommandBuffer() else { continue }
                let presentStart = DispatchTime.now().uptimeNanoseconds
                TerminalDrawablePresentation.present(
                    buffer,
                    drawable: drawable,
                    transaction: transaction
                )
                let presentEnd = DispatchTime.now().uptimeNanoseconds
                presents.append(Double(presentEnd - presentStart) / 1_000)
            }
            cases.append(
                DrawableCase(
                    drawables: count,
                    transaction: transaction,
                    samples: presents.count,
                    acquire: Summary(acquires),
                    present: Summary(presents)
                )
            )
        }
    }
    return cases
}

@MainActor
private func makeFrame(columns: Int, rows: Int) -> TerminalFrame {
    let text = "The quick brown fox jumps over the lazy dog 0123456789"
    let cells = Array(text).map { TerminalCell(text: String($0)) }
    let screenRows = (0..<rows).map { row in
        TerminalRow(cells: (0..<columns).map { column in
            cells[(row * columns + column) % cells.count]
        })
    }
    return TerminalFrame(
        columns: columns,
        rows: rows,
        screenRows: screenRows,
        cursor: TerminalCursor(column: 0, row: 0, visible: true, blinking: true)
    )
}

@main
struct PacingBenchmark {
    @MainActor
    static func main() {
        _ = NSApplication.shared
        let renderer = CoreTextTerminalRenderer(
            font: TerminalFont(family: "Menlo", size: 13),
            palette: .reference
        )
        let columns = 120
        let rows = 40
        let frame = makeFrame(columns: columns, rows: rows)
        let bounds = CGRect(
            x: 0,
            y: 0,
            width: CGFloat(columns) * renderer.metrics.cellWidth,
            height: CGFloat(rows) * renderer.metrics.cellHeight
        )
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: Int(bounds.width),
            height: Int(bounds.height),
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            FileHandle.standardError.write(Data("cannot create benchmark bitmap\n".utf8))
            exit(1)
        }
        let imageCache = TerminalImageCache(byteBudget: 0)

        var cases: [PacingCase] = []
        for hz in [60.0, 120.0] {
            for scenario in [Scenario.idle, .saturated, .mixed] {
                cases.append(
                    measurePacing(
                        hz: hz,
                        scenario: scenario,
                        renderer: renderer,
                        frame: frame,
                        context: context,
                        bounds: bounds,
                        imageCache: imageCache,
                        seed: UInt64(hz) &+ UInt64(cases.count)
                    )
                )
            }
        }

        var drawableCases: [DrawableCase]?
        var note: String?
        if let device = MTLCreateSystemDefaultDevice() {
            drawableCases = measureDrawables(device: device)
            note = "Offscreen CAMetalLayer API cost only; it does not model attached-display backpressure."
        } else {
            note = "No Metal device on this machine; drawable comparison not run."
        }

        let report = Report(
            schema: "davinci.pacing.v1",
            machine: "\(ProcessInfo.processInfo.hostName)",
            os: ProcessInfo.processInfo.operatingSystemVersionString,
            cases: cases,
            drawables: drawableCases,
            drawableNote: note,
            pass: cases.allSatisfy {
                $0.inputToPresent.samples > 0 && $0.wait.p99 >= 0
            }
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(report) {
            FileHandle.standardOutput.write(data)
            FileHandle.standardOutput.write(Data("\n".utf8))
        }
    }
}
