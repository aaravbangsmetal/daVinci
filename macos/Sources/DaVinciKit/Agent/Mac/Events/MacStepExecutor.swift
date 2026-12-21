import AppKit
import CoreGraphics
import Foundation
import os

/// Runs the whole-Mac app steps for one target: Accessibility actions through
/// `ElementTable`, and key, pointer and text events through `MacEventPoster`.
/// P20.5 and P21.6 call it through `StepExecutor`.
public final class MacStepExecutor: StepExecutor, @unchecked Sendable {
    public static let shared = MacStepExecutor()

    private struct Target {
        var pid: pid_t?
        var mode: MacEventMode
    }

    private let targetLock: OSAllocatedUnfairLock<Target>
    private let stopLock = OSAllocatedUnfairLock(initialState: UInt64(0))
    private let watcherLock = OSAllocatedUnfairLock(initialState: false)
    private let table: MacElementTableService
    private let poster: MacEventPoster

    public init(
        pid: pid_t? = nil,
        mode: MacEventMode = .background,
        table: MacElementTableService = .shared,
        poster: MacEventPoster = .shared
    ) {
        self.table = table
        self.poster = poster
        targetLock = OSAllocatedUnfairLock(initialState: Target(pid: pid, mode: mode))
        _ = MacStopCenter.shared.addHandler { [weak self] _ in
            self?.stopLock.withLock { $0 &+= 1 }
        }
    }

    /// Points the executor at the app and input mode for the current turn.
    public func configure(pid: pid_t?, mode: MacEventMode) {
        targetLock.withLock { target in
            target.pid = pid
            target.mode = mode
        }
        MacStopWatcher.shared.setDriveActive(mode == .drive)
    }

    public var pid: pid_t? {
        targetLock.withLock { $0.pid }
    }

    public var mode: MacEventMode {
        targetLock.withLock { $0.mode }
    }

    private var stopGeneration: UInt64 {
        stopLock.withLock { $0 }
    }

    public func releaseAll() {
        poster.releaseAll()
    }

    public func run(_ step: Step, mapping: FrameMapping) async -> StepOutcome {
        ensureStopWatcher()
        let generation = stopGeneration
        let target = targetLock.withLock { $0 }
        if Task.isCancelled || stopGeneration != generation {
            return StepOutcome(status: .stopped, detail: "stopped")
        }
        let outcome = await execute(step, mapping: mapping, target: target)
        if Task.isCancelled || stopGeneration != generation {
            return StepOutcome(status: .stopped, detail: "stopped")
        }
        return outcome
    }

    private func execute(_ step: Step, mapping: FrameMapping, target: Target) async -> StepOutcome {
        switch step {
        case .press(let element):
            guard let pid = target.pid else { return noTarget }
            return outcome(for: await table.press(number: element, pid: pid))
        case .focus(let element):
            guard let pid = target.pid else { return noTarget }
            return outcome(for: await table.focus(number: element, pid: pid))
        case .typeInto(let element, let text):
            guard let pid = target.pid else { return noTarget }
            return outcome(for: await table.type(number: element, text: text, pid: pid))
        case .click(let point):
            let location = mapping.screenPoint(fromFramePoint: point)
            return posted(poster.click(at: location, mode: target.mode, pid: target.pid))
        case .doubleClick(let point):
            let location = mapping.screenPoint(fromFramePoint: point)
            return posted(poster.click(at: location, count: 2, mode: target.mode, pid: target.pid))
        case .rightClick(let point):
            let location = mapping.screenPoint(fromFramePoint: point)
            return posted(poster.click(at: location, button: .right, mode: target.mode, pid: target.pid))
        case .drag(let from, let to):
            let start = mapping.screenPoint(fromFramePoint: from)
            let end = mapping.screenPoint(fromFramePoint: to)
            return posted(poster.drag(from: start, to: end, mode: target.mode, pid: target.pid))
        case .scroll(let point, let dx, let dy):
            let location = mapping.screenPoint(fromFramePoint: point)
            return posted(
                poster.scroll(
                    deltaX: Int32(dx.rounded()),
                    deltaY: Int32(dy.rounded()),
                    at: location,
                    mode: target.mode,
                    pid: target.pid
                )
            )
        case .key(let chord):
            return posted(poster.postChord(chord, mode: target.mode, pid: target.pid))
        case .typeText(let text):
            return posted(poster.typeText(text, mode: target.mode, pid: target.pid))
        case .wait(let milliseconds):
            return await wait(milliseconds: milliseconds)
        case .holdMouse:
            guard target.mode == .drive else { return driveRequired }
            let location = CGEvent(source: nil)?.location ?? .zero
            return posted(poster.holdMouse(at: location, mode: .drive, pid: nil))
        case .releaseMouse:
            guard target.mode == .drive else { return driveRequired }
            return posted(poster.releaseMouse(mode: .drive, pid: nil))
        case .movePointer(let point):
            guard target.mode == .drive else { return driveRequired }
            let location = mapping.screenPoint(fromFramePoint: point)
            return posted(poster.move(to: location, mode: .drive, pid: nil))
        case .open(let targetName):
            return await open(targetName)
        default:
            return StepOutcome(status: .failed, detail: "unsupported_step")
        }
    }

    private func ensureStopWatcher() {
        let first = watcherLock.withLock { started -> Bool in
            guard !started else { return false }
            started = true
            return true
        }
        if first {
            MacStopCenter.shared.start()
        }
    }

    private var noTarget: StepOutcome {
        StepOutcome(status: .failed, detail: "no_target_app")
    }

    private var driveRequired: StepOutcome {
        StepOutcome(status: .denied, detail: "drive_required")
    }

    private func outcome(for result: MacActionResult) -> StepOutcome {
        if result.ok {
            return StepOutcome(status: .ok, detail: result.message)
        }
        if result.code == "stale_target" {
            return StepOutcome(status: .staleTarget, detail: result.message)
        }
        return StepOutcome(status: .failed, detail: result.message)
    }

    private func posted(_ sent: Bool) -> StepOutcome {
        if sent {
            return StepOutcome(status: .ok)
        }
        if mode == .background && pid == nil {
            return noTarget
        }
        return StepOutcome(status: .failed, detail: "event_not_posted")
    }

    private func wait(milliseconds: Int) async -> StepOutcome {
        let generation = stopGeneration
        var remaining = max(0, milliseconds)
        while remaining > 0 {
            if Task.isCancelled || stopGeneration != generation {
                return StepOutcome(status: .stopped, detail: "stopped")
            }
            let slice = min(remaining, 10)
            try? await Task.sleep(for: .milliseconds(slice))
            remaining -= slice
        }
        if Task.isCancelled || stopGeneration != generation {
            return StepOutcome(status: .stopped, detail: "stopped")
        }
        return StepOutcome(status: .ok)
    }

    private func open(_ target: String) async -> StepOutcome {
        let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return StepOutcome(status: .failed, detail: "empty_target")
        }
        if let url = URL(string: trimmed), let scheme = url.scheme, scheme.count > 1 {
            let opened: Bool = await MainActor.run { NSWorkspace.shared.open(url) }
            return posted(opened)
        }
        let expanded = (trimmed as NSString).expandingTildeInPath
        if expanded.hasPrefix("/") {
            let url = URL(fileURLWithPath: expanded)
            guard FileManager.default.fileExists(atPath: expanded) else {
                return StepOutcome(status: .failed, detail: "not_found")
            }
            let opened: Bool = await MainActor.run { NSWorkspace.shared.open(url) }
            return posted(opened)
        }
        if let url = Self.applicationURL(named: trimmed) {
            let opened: Bool = await withCheckedContinuation { continuation in
                NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { _, error in
                    continuation.resume(returning: error == nil)
                }
            }
            return posted(opened)
        }
        return StepOutcome(status: .failed, detail: "app_not_found")
    }

    /// Finds an installed app by its display name in the standard application
    /// folders, or by bundle identifier when the name contains a dot.
    static func applicationURL(named name: String) -> URL? {
        let workspace = NSWorkspace.shared
        if name.contains("."), let byID = workspace.urlForApplication(withBundleIdentifier: name) {
            return byID
        }
        let fileManager = FileManager.default
        let home = fileManager.homeDirectoryForCurrentUser
        let folders = [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Applications/Utilities", isDirectory: true),
            home.appendingPathComponent("Applications", isDirectory: true),
        ]
        let wanted = name.hasSuffix(".app") ? name : "\(name).app"
        for folder in folders {
            let direct = folder.appendingPathComponent(wanted)
            if fileManager.fileExists(atPath: direct.path) {
                return direct
            }
            guard let entries = try? fileManager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else {
                continue
            }
            if let match = entries.first(where: { $0.lastPathComponent.caseInsensitiveCompare(wanted) == .orderedSame }) {
                return match
            }
        }
        return nil
    }
}
