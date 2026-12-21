import CoreGraphics
import DaVinciKit
import Foundation
import os

/// Drives the fixture model through the same `ElementTable` and
/// `StepExecutor` protocols the real whole-Mac path uses. It enforces the
/// same stale-target rule as `MacElementTableService`: an element must keep
/// its role, name and frame since the table was read.
public final class FixtureStepExecutor: ElementTable, StepExecutor, @unchecked Sendable {
    public let model: FixtureAppModel

    private struct State: @unchecked Sendable {
        var snapshot: [Element] = []
        var heldMouse = false
        var releaseCount = 0
        var dragCount = 0
        var beforeDrag: (@Sendable () -> Void)?
        var beforeElementAction: (@Sendable () -> Void)?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let stopLock = OSAllocatedUnfairLock(initialState: UInt64(0))

    public init(model: FixtureAppModel) {
        self.model = model
        _ = MacStopCenter.shared.addHandler { [weak self] _ in
            self?.stopLock.withLock { $0 &+= 1 }
        }
    }

    public var releaseCount: Int {
        state.withLock { $0.releaseCount }
    }

    public var isHoldingMouse: Bool {
        state.withLock { $0.heldMouse }
    }

    public var dragCount: Int {
        state.withLock { $0.dragCount }
    }

    public func setBeforeDragHandler(_ handler: (@Sendable () -> Void)?) {
        state.withLock { $0.beforeDrag = handler }
    }

    public func setBeforeElementActionHandler(_ handler: (@Sendable () -> Void)?) {
        state.withLock { $0.beforeElementAction = handler }
    }

    private func runBeforeElementAction() {
        let handler = state.withLock { $0.beforeElementAction }
        handler?()
    }

    /// Snapshot of the last table the executor was shown, for checks.
    public var lastSnapshot: [Element] {
        state.withLock { $0.snapshot }
    }

    // MARK: ElementTable

    public func snapshot(pid: pid_t) async throws -> [Element] {
        let elements = model.elements()
        state.withLock { $0.snapshot = elements }
        return elements
    }

    // MARK: StepExecutor

    public func releaseAll() {
        state.withLock {
            $0.heldMouse = false
            $0.releaseCount += 1
        }
    }

    public func run(_ step: Step, mapping: FrameMapping) async -> StepOutcome {
        let generation = stopLock.withLock { $0 }
        if Task.isCancelled || stopLock.withLock({ $0 }) != generation {
            return StepOutcome(status: .stopped, detail: "stopped")
        }
        let outcome = await perform(step, mapping: mapping, generation: generation)
        if Task.isCancelled || stopLock.withLock({ $0 }) != generation {
            releaseAll()
            return StepOutcome(status: .stopped, detail: "stopped")
        }
        return outcome
    }

    private func perform(
        _ step: Step,
        mapping: FrameMapping,
        generation: UInt64
    ) async -> StepOutcome {
        switch step {
        case .press(let index):
            runBeforeElementAction()
            guard let element = prepare(index) else { return staleOrMissing(index) }
            if element.isSecure {
                return StepOutcome(status: .denied, detail: "secure_field")
            }
            guard model.performPress(named: element.name) else {
                return StepOutcome(status: .failed, detail: "no_press_action")
            }
            return StepOutcome(status: .ok, detail: "pressed \(element.name)")
        case .focus(let index):
            guard prepare(index) != nil else { return staleOrMissing(index) }
            model.focus(index)
            return StepOutcome(status: .ok, detail: "focused")
        case .typeInto(let index, let text):
            runBeforeElementAction()
            guard let element = prepare(index) else { return staleOrMissing(index) }
            if element.isSecure {
                return StepOutcome(status: .denied, detail: "secure_field")
            }
            guard let field = FixtureAppModel.field(forElementName: element.name) else {
                return StepOutcome(status: .failed, detail: "not_a_field")
            }
            guard model.setField(field, value: text) else {
                return StepOutcome(status: .denied, detail: "secure_field")
            }
            return StepOutcome(status: .ok, detail: "typed")
        case .typeText(let text):
            guard model.appendText(text, to: model.focusedIndex) else {
                return StepOutcome(status: .failed, detail: "no_focused_field")
            }
            return StepOutcome(status: .ok, detail: "typed")
        case .click(let point), .doubleClick(let point), .rightClick(let point):
            let location = mapping.screenPoint(fromFramePoint: point)
            guard let element = model.elements().last(where: { $0.frame.contains(location) }) else {
                return StepOutcome(status: .failed, detail: "no_element")
            }
            if element.isSecure { return StepOutcome(status: .denied, detail: "secure_field") }
            if element.role == "button" {
                return model.performPress(named: element.name)
                    ? StepOutcome(status: .ok)
                    : StepOutcome(status: .failed, detail: "no_press_action")
            }
            return StepOutcome(status: .ok, detail: "clicked")
        case .drag(let from, let to):
            let start = mapping.screenPoint(fromFramePoint: from)
            let end = mapping.screenPoint(fromFramePoint: to)
            let dragHandler = state.withLock { state -> (@Sendable () -> Void)? in
                state.heldMouse = true
                return state.beforeDrag
            }
            dragHandler?()
            if Task.isCancelled || stopLock.withLock({ $0 }) != generation {
                releaseAll()
                return StepOutcome(status: .stopped, detail: "stopped_mid_drag")
            }
            guard model.drawSquare(from: start, to: end) else {
                releaseAll()
                return StepOutcome(status: .failed, detail: "outside_canvas")
            }
            state.withLock {
                $0.heldMouse = false
                $0.dragCount += 1
            }
            return StepOutcome(status: .ok, detail: "canvas_changed")
        case .scroll(_, let dx, let dy):
            _ = dx
            model.scroll(by: Double(dy))
            return StepOutcome(status: .ok, detail: "scrolled")
        case .key(let chord):
            return StepOutcome(status: .ok, detail: "key \(chord)")
        case .wait(let milliseconds):
            var remaining = max(0, milliseconds)
            while remaining > 0 {
                if Task.isCancelled || stopLock.withLock({ $0 }) != generation {
                    return StepOutcome(status: .stopped, detail: "stopped")
                }
                let slice = min(remaining, 10)
                try? await Task.sleep(for: .milliseconds(slice))
                remaining -= slice
            }
            return StepOutcome(status: .ok)
        case .holdMouse:
            state.withLock { $0.heldMouse = true }
            return StepOutcome(status: .ok)
        case .releaseMouse:
            state.withLock { $0.heldMouse = false }
            return StepOutcome(status: .ok)
        case .movePointer:
            return StepOutcome(status: .ok)
        case .open:
            return StepOutcome(status: .failed, detail: "handled_by_loop")
        default:
            return StepOutcome(status: .failed, detail: "unsupported_step")
        }
    }

    private func staleOrMissing(_ index: Int) -> StepOutcome {
        let current = model.elements()
        if current.contains(where: { $0.index == index }) {
            return StepOutcome(status: .staleTarget, detail: "stale_target")
        }
        return StepOutcome(status: .failed, detail: "not_found")
    }

    /// Re-reads the table, stores it as the current snapshot and checks the
    /// element still has the role, name and frame the brain was shown.
    private func prepare(_ index: Int) -> Element? {
        let current = model.elements()
        let previous = state.withLock { state -> [Element] in
            let old = state.snapshot
            state.snapshot = current
            return old
        }
        guard let now = current.first(where: { $0.index == index }) else { return nil }
        if let old = previous.first(where: { $0.index == index }) {
            guard old.role == now.role, old.name == now.name,
                  abs(old.frame.minX - now.frame.minX) <= 0.5,
                  abs(old.frame.minY - now.frame.minY) <= 0.5,
                  abs(old.frame.width - now.frame.width) <= 0.5,
                  abs(old.frame.height - now.frame.height) <= 0.5
            else { return nil }
        }
        return now
    }
}
