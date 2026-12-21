import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

/// The app Ask is acting in for a whole-Mac turn.
public struct WholeMacTarget: Equatable, Sendable {
    public var pid: pid_t
    public var name: String
    public var windowFrame: CGRect

    public init(pid: pid_t, name: String, windowFrame: CGRect = .zero) {
        self.pid = pid
        self.name = name
        self.windowFrame = windowFrame
    }
}

/// What one observation of the target saw: its element table, whether a
/// sheet is open (when the host can say) and the newest frame sequence.
public struct WholeMacObservation: Equatable, Sendable {
    public var target: WholeMacTarget?
    public var elements: [Element]
    public var sheetOpen: Bool?
    public var frameSequence: UInt64?

    public init(
        target: WholeMacTarget?,
        elements: [Element],
        sheetOpen: Bool? = nil,
        frameSequence: UInt64? = nil
    ) {
        self.target = target
        self.elements = elements
        self.sheetOpen = sheetOpen
        self.frameSequence = frameSequence
    }
}

public struct WholeMacTurnContext: Sendable {
    public var observation: WholeMacObservation
    public var mapping: FrameMapping
    public var frame: Frame?

    public init(observation: WholeMacObservation, mapping: FrameMapping, frame: Frame?) {
        self.observation = observation
        self.mapping = mapping
        self.frame = frame
    }
}

public struct WholeMacOpenResult: Sendable {
    public let ok: Bool
    public let target: WholeMacTarget?

    public init(ok: Bool, target: WholeMacTarget? = nil) {
        self.ok = ok
        self.target = target
    }
}

/// The whole-Mac turn driver (P21.6): picks the target app, builds its
/// element table, takes a frame only when it changed, runs gated steps through
/// the executor, and answers "is it done" locally from value changes, a
/// closed sheet or a changed frame.
@MainActor
public final class WholeMacDriver {
    public var targetResolver: () -> WholeMacTarget?
    public var table: any ElementTable & Sendable
    public var frames: any FrameSource & Sendable
    public var executor: any StepExecutor & Sendable
    public var openApp: (String) async -> WholeMacOpenResult
    public var windowFrame: (pid_t) async -> CGRect?
    public var sheetOpen: ((pid_t) -> Bool?)?

    public private(set) var activeTarget: WholeMacTarget?
    public private(set) var lastFrameSequence: UInt64?
    public private(set) var lastMapping = FrameMapping()
    public private(set) var lastFrame: Frame?

    public init(
        targetResolver: @escaping () -> WholeMacTarget? = { nil },
        table: any ElementTable & Sendable = MacHands.table,
        frames: any FrameSource & Sendable = MacHands.frames,
        executor: any StepExecutor & Sendable = MacHands.executor,
        openApp: @escaping (String) async -> WholeMacOpenResult = { _ in WholeMacOpenResult(ok: false) },
        windowFrame: @escaping (pid_t) async -> CGRect? = { _ in nil },
        sheetOpen: ((pid_t) -> Bool?)? = nil
    ) {
        self.targetResolver = targetResolver
        self.table = table
        self.frames = frames
        self.executor = executor
        self.openApp = openApp
        self.windowFrame = windowFrame
        self.sheetOpen = sheetOpen
    }

    /// The app's live driver: the frontmost non-daVinci app, the Accessibility
    /// table, the change-gated capture, the step executor and `NSWorkspace`.
    public static func live() -> WholeMacDriver {
        WholeMacDriver(
            targetResolver: { WholeMacDriver.frontmostOtherApp() },
            table: MacHands.table,
            frames: MacHands.frames,
            executor: MacHands.executor,
            openApp: { destination in await WholeMacDriver.openApp(named: destination) },
            windowFrame: { pid in await WholeMacDriver.readWindowFrame(pid: pid) },
            sheetOpen: nil
        )
    }

    public func reset() {
        activeTarget = nil
        lastFrameSequence = nil
        lastMapping = FrameMapping()
        lastFrame = nil
    }

    public func setActiveTarget(_ target: WholeMacTarget?) {
        activeTarget = target
    }

    private func resolvedTarget() -> WholeMacTarget? {
        if let activeTarget { return activeTarget }
        return targetResolver()
    }

    public func prepareTurn() async -> WholeMacTurnContext {
        let target = resolvedTarget()
        var elements: [Element] = []
        if let target {
            elements = (try? await table.snapshot(pid: target.pid)) ?? []
        }
        if target != nil {
            if let frame = await frames.latest(after: lastFrameSequence, timeout: .milliseconds(1)) {
                lastFrameSequence = frame.sequence
                lastMapping = frame.mapping
                lastFrame = frame
            }
        }
        let observation = WholeMacObservation(
            target: target,
            elements: elements,
            sheetOpen: target.flatMap { sheetOpen?($0.pid) },
            frameSequence: lastFrameSequence
        )
        return WholeMacTurnContext(
            observation: observation,
            mapping: lastMapping,
            frame: lastFrame
        )
    }

    public func observe() async -> WholeMacObservation {
        let target = resolvedTarget()
        var elements: [Element] = []
        if let target {
            elements = (try? await table.snapshot(pid: target.pid)) ?? []
        }
        return WholeMacObservation(
            target: target,
            elements: elements,
            sheetOpen: target.flatMap { sheetOpen?($0.pid) },
            frameSequence: lastFrameSequence
        )
    }

    /// Waits for a changed frame up to `timeout`; returns it when one arrives.
    @discardableResult
    public func waitForChange(timeout: Duration) async -> Frame? {
        guard let frame = await frames.latest(after: lastFrameSequence, timeout: timeout) else {
            return nil
        }
        lastFrameSequence = frame.sequence
        lastMapping = frame.mapping
        lastFrame = frame
        return frame
    }

    public func handleOpen(_ destination: String) async -> StepOutcome {
        let result = await openApp(destination)
        if let target = result.target {
            activeTarget = target
        }
        if result.ok {
            return StepOutcome(
                status: .ok,
                detail: result.target.map { "opened \($0.name)" } ?? "opened"
            )
        }
        return StepOutcome(status: .failed, detail: "app_not_found")
    }

    public func dispatch(
        _ step: Step,
        mapping: FrameMapping,
        driveEnabled: Bool,
        target: WholeMacTarget?
    ) async -> StepOutcome {
        if let mac = executor as? MacStepExecutor {
            mac.configure(pid: target?.pid, mode: driveEnabled ? .drive : .background)
        }
        return await executor.run(step, mapping: mapping)
    }

    /// The local "is it done" check: a sheet closed, an element value changed,
    /// or a new frame arrived. A changed target app means the next turn still
    /// needs to plan against it.
    public func localDone(before: WholeMacObservation, after: WholeMacObservation) -> Bool {
        if before.target != after.target { return false }
        if before.sheetOpen == true, after.sheetOpen == false { return true }
        if Self.valueChanged(before: before.elements, after: after.elements) { return true }
        if let old = before.frameSequence, let new = after.frameSequence, new > old { return true }
        return false
    }

    private static func valueChanged(before: [Element], after: [Element]) -> Bool {
        for old in before where !old.isSecure {
            guard let new = after.first(where: { $0.index == old.index }) else { continue }
            if old.role != new.role || old.name != new.name { continue }
            if old.value != new.value { return true }
        }
        return false
    }

    // MARK: Live target resolution

    public static func frontmostOtherApp() -> WholeMacTarget? {
        let own = ProcessInfo.processInfo.processIdentifier
        let ownBundle = Bundle.main.bundleIdentifier
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        if app.processIdentifier == own { return nil }
        if let ownBundle, app.bundleIdentifier == ownBundle { return nil }
        return WholeMacTarget(
            pid: app.processIdentifier,
            name: app.localizedName ?? "",
            windowFrame: .zero
        )
    }

    public static func openApp(named destination: String) async -> WholeMacOpenResult {
        let trimmed = destination.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return WholeMacOpenResult(ok: false) }
        if let url = URL(string: trimmed), let scheme = url.scheme, scheme.count > 1 {
            let opened = await MainActor.run { NSWorkspace.shared.open(url) }
            return WholeMacOpenResult(ok: opened, target: nil)
        }
        let expanded = (trimmed as NSString).expandingTildeInPath
        if expanded.hasPrefix("/") {
            let url = URL(fileURLWithPath: expanded)
            guard FileManager.default.fileExists(atPath: expanded) else {
                return WholeMacOpenResult(ok: false)
            }
            let opened = await MainActor.run { NSWorkspace.shared.open(url) }
            return WholeMacOpenResult(ok: opened, target: nil)
        }
        guard let appURL = MacStepExecutor.applicationURL(named: trimmed) else {
            return WholeMacOpenResult(ok: false)
        }
        let running: NSRunningApplication? = await withCheckedContinuation { continuation in
            NSWorkspace.shared.openApplication(
                at: appURL,
                configuration: NSWorkspace.OpenConfiguration()
            ) { app, _ in
                continuation.resume(returning: app)
            }
        }
        guard let running else { return WholeMacOpenResult(ok: false) }
        let name = running.localizedName ?? trimmed
        let pid = running.processIdentifier
        let frame = await readWindowFrame(pid: pid) ?? .zero
        return WholeMacOpenResult(
            ok: true,
            target: WholeMacTarget(pid: pid, name: name, windowFrame: frame)
        )
    }

    public static func readWindowFrame(pid: pid_t) async -> CGRect? {
        let height = NSScreen.screens.first?.frame.height ?? 0
        return await withCheckedContinuation { continuation in
            AXWindowFrameSource.shared.read(frontmostPID: pid, primaryHeight: height) { frame in
                continuation.resume(returning: frame)
            }
        }
    }
}
