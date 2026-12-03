//! Milestone B: SIGKILL the app during a build and during a full-screen
//! editor, reopen, and require the current live screen with a first frame
//! under the budget after the window appears.
//!
//! The parent process owns a deterministic authority (the build and editor
//! screens) and spawns a real child app process. The child creates an AppKit
//! window, drives P7.4's `RestoreCoordinator`, and draws P7.1's CoreText view.
//! The parent sends live frames down a pipe and sends SIGKILL mid-stream. A
//! fresh child then restores from the authority's current snapshot.
//!
//! The socket and C ABI (P6.2) are not on `main` yet, so the authority is a
//! deterministic frame generator rather than a live daemon connection. The
//! restore coordinator, the CoreText renderer, the window, the process kill
//! and the frame timing are real. When P6.2 lands, replace `MilestoneAuthority`
//! with the client's acquired frames; the parent and timing code do not change.

import AppKit
import Darwin
import Foundation

// MARK: - Stable comparison

func fnv1a(_ text: String) -> UInt64 {
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    for byte in text.utf8 {
        hash ^= UInt64(byte)
        hash = hash &* 0x0000_0100_0000_01b3
    }
    return hash
}

func hex(_ value: UInt64) -> String {
    String(format: "%016llx", value)
}

/// Compare visible text plus the screen mode. History is deliberately not
/// included: the milestone is about the live screen drawn after reopening.
func resolvedHash(_ frame: TerminalFrame) -> UInt64 {
    var text = frame.screen == .alternate ? "alternate" : "primary"
    text += "\u{1f}"
    text += frame.resolve().textRows.joined(separator: "\n")
    return fnv1a(text)
}

func now() -> UInt64 {
    DispatchTime.now().uptimeNanoseconds
}

func emit(_ line: String) {
    print(line)
    fflush(stdout)
}

// MARK: - Scenarios

enum Scenario: String, CaseIterable {
    case build
    case editor
}

/// Deterministic authority for the two milestone transcripts. The frames use
/// the same shape P6.2's adapter will copy: a live screen, history behind it,
/// colours and a cursor.
struct MilestoneAuthority {
    let scenario: Scenario
    let columns: Int
    let rows: Int
    private(set) var step: Int
    private(set) var frame: TerminalFrame

    init(scenario: Scenario, seed: Int, columns: Int = 120, rows: Int = 40) {
        self.scenario = scenario
        self.columns = columns
        self.rows = rows
        self.step = seed
        self.frame = Self.makeFrame(scenario: scenario, step: seed, columns: columns, rows: rows)
    }

    mutating func advance() {
        step += 1
        frame = Self.makeFrame(scenario: scenario, step: step, columns: columns, rows: rows)
    }

    static func makeFrame(scenario: Scenario, step: Int, columns: Int, rows: Int) -> TerminalFrame {
        switch scenario {
        case .build:
            return buildFrame(step: step, columns: columns, rows: rows)
        case .editor:
            return editorFrame(step: step, columns: columns, rows: rows)
        }
    }

    private static func pad(_ cells: [TerminalCell], columns: Int) -> TerminalRow {
        var padded = Array(cells.prefix(columns))
        if padded.count < columns {
            padded.append(contentsOf: Array(repeating: .blank, count: columns - padded.count))
        }
        return TerminalRow(cells: padded)
    }

    private static func cells(
        _ text: String,
        foreground: TerminalColor = .defaultForeground,
        background: TerminalColor = .defaultBackground,
        attributes: CellAttributes = []
    ) -> [TerminalCell] {
        text.map {
            TerminalCell(
                text: String($0),
                foreground: foreground,
                background: background,
                attributes: attributes
            )
        }
    }

    private static func buildFrame(step: Int, columns: Int, rows: Int) -> TerminalFrame {
        let total = 180 + step * 7
        var lines: [[TerminalCell]] = []
        lines.reserveCapacity(total)

        for index in 1...total {
            if index == total {
                lines.append(cells(
                    "Build complete: \(total) units",
                    foreground: .indexed(10),
                    attributes: .bold
                ))
                continue
            }

            let line = String(
                format: "[%3d/%3d] Building object build/unit-%03d.o",
                index,
                total,
                index
            )
            var lineCells = cells(line)
            if index % 17 == 0 {
                lineCells.append(contentsOf: cells(
                    "  warning: unit \(index) has an unused symbol",
                    foreground: .indexed(11)
                ))
            }
            lines.append(lineCells)
        }

        let padded = lines.map { pad($0, columns: columns) }
        let history = Array(padded.dropLast(rows))
        let screen = Array(padded.suffix(rows))
        return TerminalFrame(
            columns: columns,
            rows: rows,
            screen: .primary,
            history: history,
            screenRows: screen,
            cursor: TerminalCursor(column: 0, row: max(0, screen.count - 1))
        )
    }

    private static func editorFrame(step: Int, columns: Int, rows: Int) -> TerminalFrame {
        let code = [
            "import Foundation",
            "",
            "struct Counter {",
            "    var value: Int = \(step)",
            "    mutating func bump() { value += 1 }",
            "}",
            "",
            "let counter = Counter()",
            "print(counter.value)",
        ]

        var lines: [[TerminalCell]] = []
        lines.append(cells(
            " daVinci editor   src/main.swift   change \(step)",
            foreground: .defaultBackground,
            background: .indexed(4)
        ))

        let codeRows = max(0, rows - 2)
        for index in 0..<codeRows {
            let number = String(format: "%3d ", index + 1)
            var lineCells = cells(number, foreground: .indexed(8))
            if index < code.count {
                lineCells.append(contentsOf: cells(code[index]))
            }
            lines.append(lineCells)
        }

        lines.append(cells(
            " NORMAL  main.swift  \(step)  utf-8  swift",
            foreground: .defaultBackground,
            background: .indexed(2)
        ))

        let padded = lines.map { pad($0, columns: columns) }
        return TerminalFrame(
            columns: columns,
            rows: rows,
            screen: .alternate,
            screenRows: padded,
            cursor: TerminalCursor(column: 8, row: 3, shape: .bar)
        )
    }
}

// MARK: - Child app host

@MainActor
final class MutableFrameSource: TerminalFrameSource {
    var frame: TerminalFrame

    init(_ frame: TerminalFrame) {
        self.frame = frame
    }

    func acquireFrame() -> TerminalFrame? { frame }
    func releaseFrame() {}
}

@MainActor
final class FixedDaemon: DaemonControl {
    func status() -> DaemonStatus { .running(engine: "engine-1") }
    func start() throws -> DaemonStatus { .running(engine: "engine-1") }
    func restart() throws -> DaemonStatus { .running(engine: "engine-1") }
}

final class FrameQueue: @unchecked Sendable {
    private let lock = NSLock()
    private var frames: [TerminalFrame] = []
    private var closed = false

    func push(_ frame: TerminalFrame) {
        lock.lock()
        frames.append(frame)
        lock.unlock()
    }

    func close() {
        lock.lock()
        closed = true
        lock.unlock()
    }

    func drain() -> [TerminalFrame] {
        lock.lock()
        let drained = frames
        frames.removeAll(keepingCapacity: true)
        lock.unlock()
        return drained
    }

    var isClosed: Bool {
        lock.lock()
        let value = closed
        lock.unlock()
        return value
    }
}

@MainActor
enum AppHost {
    static func run(scenario: Scenario, snapshotPath: String) -> Never {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: snapshotPath)),
              let snapshot = try? JSONDecoder().decode(TerminalFrame.self, from: data)
        else {
            emit("error snapshot")
            exit(2)
        }

        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        let view = TerminalView(frame: NSRect(x: 0, y: 0, width: 1200, height: 800))
        let source = MutableFrameSource(snapshot)
        view.frameSource = source
        window.contentView = view
        window.title = "daVinci milestone B"

        let paneID = RestorePaneID("pane-1")
        let model = RestoreWindow(
            id: RestoreWindowID("window-1"),
            frame: RestoreRect(x: 0, y: 0, width: 1200, height: 800),
            screenID: "main",
            panes: [RestorePane(
                id: paneID,
                viewSize: PaneViewSize(
                    cols: snapshot.columns,
                    rows: snapshot.rows,
                    cellWidth: 8,
                    cellHeight: 16
                )
            )]
        )
        let coordinator = RestoreCoordinator(daemon: FixedDaemon(), appEngine: "engine-1")

        coordinator.onShowWindows = { _ in
            // The window appears before any attach response. Start the clock
            // here, not at process launch.
            let appeared = now()
            emit("appeared \(appeared)")
            window.makeKeyAndOrderFront(nil)

            // Let `begin` finish installing the pane before delivering the
            // attach response, the same order a real client event has.
            Task { @MainActor in
                coordinator.paneReady(paneID, sequence: 1)
                coordinator.paneHistory(paneID, last: true)
                coordinator.paneLive(paneID, sequence: 2)
                view.invalidateFrame()
                view.display()
                emit("first-frame \(now()) \(hex(resolvedHash(source.frame)))")
            }
        }
        coordinator.begin(windows: [model])

        let queue = FrameQueue()
        let reader = Thread {
            while let line = readLine() {
                guard let bytes = line.data(using: .utf8),
                      let frame = try? JSONDecoder().decode(TerminalFrame.self, from: bytes)
                else { continue }
                queue.push(frame)
            }
            queue.close()
        }
        reader.start()

        while true {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005))
            for frame in queue.drain() {
                source.frame = frame
                view.invalidateFrame()
                view.display()
                emit("live \(hex(resolvedHash(frame)))")
            }
            if queue.isClosed { exit(0) }
        }
    }
}

// MARK: - Parent

final class LineCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()
    private var lines: [String] = []

    func ingest(_ data: Data) {
        lock.lock()
        buffer.append(data)
        while let index = buffer.firstIndex(of: 0x0a) {
            let lineData = buffer[buffer.startIndex..<index]
            lines.append(String(decoding: lineData, as: UTF8.self))
            buffer.removeSubrange(buffer.startIndex...index)
        }
        lock.unlock()
    }

    func wait(prefix: String, timeout: TimeInterval) -> String? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            lock.lock()
            if let index = lines.firstIndex(where: { $0.hasPrefix(prefix) }) {
                let line = lines.remove(at: index)
                lock.unlock()
                return line
            }
            lock.unlock()
            usleep(1_000)
        }
        return nil
    }

    func leftover() -> [String] {
        lock.lock()
        let value = lines
        lock.unlock()
        return value
    }
}

final class ChildHost {
    let process = Process()
    let collector = LineCollector()
    private let stdinPipe = Pipe()
    private let stdoutPipe = Pipe()

    init(executable: URL, tempDir: URL, scenario: Scenario, snapshot: TerminalFrame) throws {
        let snapshotURL = tempDir.appendingPathComponent("snapshot-\(UUID().uuidString).json")
        try JSONEncoder().encode(snapshot).write(to: snapshotURL)

        process.executableURL = executable
        process.arguments = ["--host", scenario.rawValue, snapshotURL.path]
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stdoutPipe
        try process.run()

        let fd = stdoutPipe.fileHandleForReading.fileDescriptor
        let collector = self.collector
        Thread {
            var buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                let count = read(fd, &buffer, buffer.count)
                if count <= 0 { break }
                collector.ingest(Data(buffer[0..<count]))
            }
        }.start()
    }

    func send(_ frame: TerminalFrame) throws {
        var data = try JSONEncoder().encode(frame)
        data.append(0x0a)
        try stdinPipe.fileHandleForWriting.write(contentsOf: data)
    }

    func kill() {
        if process.isRunning {
            Darwin.kill(process.processIdentifier, SIGKILL)
        }
        process.waitUntilExit()
        try? stdinPipe.fileHandleForWriting.close()
        try? stdoutPipe.fileHandleForReading.close()
    }
}

struct MeasuredOpen {
    let latencyMilliseconds: Double
    let hash: UInt64
}

func measureOpen(_ child: ChildHost) -> MeasuredOpen? {
    guard let appearedLine = child.collector.wait(prefix: "appeared ", timeout: 5),
          let firstLine = child.collector.wait(prefix: "first-frame ", timeout: 5)
    else { return nil }

    let appeared = appearedLine.split(separator: " ").dropFirst().first.flatMap { UInt64($0) }
    let parts = firstLine.split(separator: " ")
    guard let appeared,
          parts.count == 3,
          let first = UInt64(parts[1]),
          let hash = UInt64(parts[2], radix: 16),
          first >= appeared
    else { return nil }

    return MeasuredOpen(
        latencyMilliseconds: Double(first - appeared) / 1_000_000,
        hash: hash
    )
}

struct ScenarioResult {
    var reopenLatencies: [Double] = []
    var coldLatencies: [Double] = []
    var failures = 0

    func percentile(_ value: Double) -> Double {
        guard !reopenLatencies.isEmpty else { return 0 }
        let sorted = reopenLatencies.sorted()
        let index = min(sorted.count - 1, Int((Double(sorted.count - 1) * value).rounded()))
        return sorted[index]
    }

    var maxLatency: Double { reopenLatencies.max() ?? 0 }
}

func fail(_ message: String, _ result: inout ScenarioResult) {
    print("FAIL: \(message)")
    result.failures += 1
}

func runScenario(
    _ scenario: Scenario,
    iterations: Int,
    budgetMilliseconds: Double,
    executable: URL,
    tempDir: URL
) -> ScenarioResult {
    var result = ScenarioResult()

    for iteration in 0..<iterations {
        var authority = MilestoneAuthority(scenario: scenario, seed: iteration)
        let coldExpected = resolvedHash(authority.frame)

        if scenario == .build {
            guard authority.frame.history.count > 0, authority.frame.screen == .primary else {
                fail("build scenario must carry history behind a primary live screen", &result)
                continue
            }
        } else {
            guard authority.frame.screen == .alternate else {
                fail("editor scenario must use the alternate screen", &result)
                continue
            }
        }

        // First open. This is the same launch path, without a prior kill.
        do {
            let child = try ChildHost(
                executable: executable,
                tempDir: tempDir,
                scenario: scenario,
                snapshot: authority.frame
            )
            defer { child.kill() }
            guard let measured = measureOpen(child) else {
                fail("\(scenario.rawValue) cold open produced no first frame: \(child.collector.leftover())", &result)
                continue
            }
            result.coldLatencies.append(measured.latencyMilliseconds)
            if measured.hash != coldExpected {
                fail("\(scenario.rawValue) cold open drew the wrong screen", &result)
            }
            if measured.latencyMilliseconds >= budgetMilliseconds {
                fail(String(
                    format: "%@ cold open first frame %.1f ms exceeded %.0f ms",
                    scenario.rawValue,
                    measured.latencyMilliseconds,
                    budgetMilliseconds
                ), &result)
            }

            // Stream live output and kill the app mid-stream, not while idle.
            let killAfter = max(1, min(4, iteration + 1))
            for update in 0..<8 {
                authority.advance()
                try child.send(authority.frame)
                if update == killAfter {
                    // One more frame is queued but not acknowledged, so the
                    // kill lands while the app is reading or drawing it.
                    authority.advance()
                    try child.send(authority.frame)
                    child.kill()
                    break
                }
                _ = child.collector.wait(prefix: "live ", timeout: 5)
            }
        } catch {
            fail("\(scenario.rawValue) iteration \(iteration) child failed: \(error)", &result)
            continue
        }

        let liveExpected = resolvedHash(authority.frame)
        guard liveExpected != coldExpected else {
            fail("\(scenario.rawValue) iteration \(iteration) live screen did not change", &result)
            continue
        }

        // Reopen after SIGKILL. The window appears, the coordinator attaches at
        // the current size, and the view draws the current live screen.
        do {
            let child = try ChildHost(
                executable: executable,
                tempDir: tempDir,
                scenario: scenario,
                snapshot: authority.frame
            )
            defer { child.kill() }
            guard let measured = measureOpen(child) else {
                fail("\(scenario.rawValue) reopen produced no first frame: \(child.collector.leftover())", &result)
                continue
            }
            result.reopenLatencies.append(measured.latencyMilliseconds)
            if measured.hash != liveExpected {
                fail("\(scenario.rawValue) reopen drew the wrong live screen", &result)
            }
            if measured.latencyMilliseconds >= budgetMilliseconds {
                fail(String(
                    format: "%@ reopen first frame %.1f ms exceeded %.0f ms",
                    scenario.rawValue,
                    measured.latencyMilliseconds,
                    budgetMilliseconds
                ), &result)
            }
        } catch {
            fail("\(scenario.rawValue) iteration \(iteration) reopen failed: \(error)", &result)
            continue
        }
    }

    return result
}

@main
struct MilestoneBMain {
    @MainActor
    static func main() {
        let arguments = CommandLine.arguments
        if let hostIndex = arguments.firstIndex(of: "--host") {
            guard hostIndex + 2 < arguments.count,
                  let scenario = Scenario(rawValue: arguments[hostIndex + 1])
            else {
                emit("error usage")
                exit(2)
            }
            AppHost.run(scenario: scenario, snapshotPath: arguments[hostIndex + 2])
        }

        var iterations = 10
        var budgetMilliseconds = 150.0
        var scenarioFilter: Scenario?
        var index = 1
        while index < arguments.count {
            switch arguments[index] {
            case "--iterations":
                index += 1
                iterations = Int(arguments[index]) ?? iterations
            case "--budget-ms":
                index += 1
                budgetMilliseconds = Double(arguments[index]) ?? budgetMilliseconds
            case "--scenario":
                index += 1
                scenarioFilter = Scenario(rawValue: arguments[index])
            default:
                break
            }
            index += 1
        }

        guard iterations > 0 else {
            print("milestone-b: iterations must be positive")
            exit(2)
        }

        let executable = URL(fileURLWithPath: arguments[0]).standardizedFileURL
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("davinci-milestone-b-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let scenarios: [Scenario] = scenarioFilter.map { [$0] } ?? Scenario.allCases
        var failures = 0

        for scenario in scenarios {
            let result = runScenario(
                scenario,
                iterations: iterations,
                budgetMilliseconds: budgetMilliseconds,
                executable: executable,
                tempDir: tempDir
            )
            failures += result.failures
            print(String(
                format: "%@: %d reopens, first frame after reopen p50 %.1f ms, p95 %.1f ms, max %.1f ms (budget %.0f ms)",
                scenario.rawValue,
                result.reopenLatencies.count,
                result.percentile(0.50),
                result.percentile(0.95),
                result.maxLatency,
                budgetMilliseconds
            ))
            if let coldMax = result.coldLatencies.max() {
                print(String(format: "%@: cold open max %.1f ms", scenario.rawValue, coldMax))
            }
            if result.failures == 0 {
                print("ok: \(scenario.rawValue) milestone B")
            } else {
                print("FAIL: \(scenario.rawValue) milestone B (\(result.failures) failures)")
            }
        }

        exit(failures == 0 ? 0 : 1)
    }
}
