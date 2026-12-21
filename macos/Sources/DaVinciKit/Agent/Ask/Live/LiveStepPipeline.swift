import CoreGraphics
import Foundation

/// Runs the steps a realtime model asks for through the same parser and gate
/// as every other brain, arms the companion before acting, and executes them
/// through `StepExecutor`. Barge-in changes the generation and clears the
/// queue, so a cancelled turn's remaining steps never run.
@MainActor
public final class LiveStepPipeline {
    public typealias Router = @MainActor (String, JSONValue) async -> JSONValue?
    public typealias Confirm = @MainActor (String) async -> Bool

    // Both seams are thread-safe implementations; the protocol has no Sendable
    // requirement, so the reference is passed to their nonisolated methods.
    private nonisolated(unsafe) let executor: any StepExecutor
    private let surfaces: (any AskSurfaces)?
    private nonisolated(unsafe) let companion: (any Companion)?
    private let router: Router
    private let confirm: Confirm
    private var parser = StepParser()
    private var context = GateContext()
    public private(set) var mapping = FrameMapping()
    public private(set) var outcomes: [(Step, StepOutcome)] = []

    private var pending: [Step] = []
    private var draining = false
    private var generation: UInt64 = 0

    public init(
        executor: any StepExecutor = MacStepExecutor.shared,
        surfaces: (any AskSurfaces)? = nil,
        companion: (any Companion)? = nil,
        router: @escaping Router = LiveStepPipeline.defaultRouter,
        confirm: @escaping Confirm = LiveStepPipeline.confirmWithCard
    ) {
        self.executor = executor
        self.surfaces = surfaces ?? AskSurfaceRegistry.current
        self.companion = companion
        self.router = router
        self.confirm = confirm
    }

    public static let defaultRouter: Router = { method, params in
        let result = await AgentRouter.shared.handle(
            method: method,
            params: params,
            context: AgentCallContext(clientKind: "ask")
        )
        switch result {
        case .success(let value): return value
        case .failure: return nil
        }
    }

    public static let confirmWithCard: Confirm = { reason in
        guard let controller = AskSurfaceRegistry.current as? AnswersAndMarksController else {
            return false
        }
        return await withCheckedContinuation { continuation in
            let once = ResumeOnce()
            controller.showConfirmation(
                question: reason,
                anchor: .pointer,
                onAllow: { once.run { continuation.resume(returning: true) } },
                onDeny: { once.run { continuation.resume(returning: false) } }
            )
        }
    }

    public func configure(context: GateContext, mapping: FrameMapping = FrameMapping()) {
        self.context = context
        self.mapping = mapping
    }

    /// Feed one complete step line from a provider's tool call.
    public func enqueue(line: String) {
        let steps = parser.feed(line + "\n")
        guard !steps.isEmpty else { return }
        enqueue(steps)
    }

    /// Feed several complete step lines.
    public func enqueue(lines: [String]) {
        var steps: [Step] = []
        for line in lines {
            steps.append(contentsOf: parser.feed(line + "\n"))
        }
        steps.append(contentsOf: parser.finish())
        guard !steps.isEmpty else { return }
        enqueue(steps)
    }

    public func enqueue(_ steps: [Step]) {
        guard !steps.isEmpty else { return }
        pending.append(contentsOf: steps)
        guard !draining else { return }
        draining = true
        Task { [weak self] in
            await self?.drain()
        }
    }

    /// Stop the model's turn and every queued step.
    public func bargeIn() {
        generation &+= 1
        pending.removeAll()
        parser.reset()
        executor.releaseAll()
    }

    /// Show a spoken caption from the realtime model as a `say` bubble.
    public func caption(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        _ = surfaces?.show(.say(String(trimmed.prefix(StepLimits.shortText))), anchor: .pointer)
    }

    private func drain() async {
        defer { draining = false }
        while !pending.isEmpty {
            let expected = generation
            let step = pending.removeFirst()
            let outcome = await run(step, generation: expected)
            guard expected == generation else { return }
            outcomes.append((step, outcome))
        }
    }

    private func run(_ step: Step, generation expected: UInt64) async -> StepOutcome {
        let verdict = Gate.check(step, context: context)
        switch verdict {
        case .deny(let reason):
            return StepOutcome(status: .denied, detail: reason)
        case .confirm(let reason):
            let allowed = await confirm(reason)
            guard expected == generation else { return StepOutcome(status: .stopped, detail: "stopped") }
            guard allowed else {
                return StepOutcome(status: .denied, detail: "the person declined")
            }
        case .allow:
            break
        }
        guard expected == generation else { return StepOutcome(status: .stopped, detail: "stopped") }

        switch step {
        case .say, .answer, .point, .circle, .highlight, .box, .arrow, .step, .note,
             .edit, .move, .pin, .erase, .clear:
            _ = surfaces?.show(step, anchor: .pointer)
            return StepOutcome(status: .ok)

        case .ask(let text):
            caption(text)
            return StepOutcome(status: .ok)

        case .done(let text):
            if !text.isEmpty { caption(text) }
            return StepOutcome(status: .ok)

        case .doAction(let id, let pane):
            var params: [String: JSONValue] = ["action": .string(id)]
            if let pane { params["pane"] = .string(pane) }
            let reply = await router("actions.invoke", .object(params))
            return reply == nil
                ? StepOutcome(status: .failed, detail: "action_not_run")
                : StepOutcome(status: .ok, detail: id)

        case .set(let key, let value):
            let reply = await router("config.set", .object(["key": .string(key), "value": .string(value)]))
            return reply == nil
                ? StepOutcome(status: .failed, detail: "setting_not_applied")
                : StepOutcome(status: .ok, detail: key)

        case .read, .run, .send:
            // DaVinci steps run through the Ask loop (P20.5), which does not
            // exist yet on this branch; the attempt is reported, never faked.
            return StepOutcome(status: .failed, detail: "daemon_step_unavailable")

        default:
            await armCompanion(for: step)
            guard expected == generation else { return StepOutcome(status: .stopped, detail: "stopped") }
            let outcome = await executor.run(step, mapping: mapping)
            guard expected == generation else { return StepOutcome(status: .stopped, detail: "stopped") }
            return outcome
        }
    }

    private func armCompanion(for step: Step) async {
        guard let companion else { return }
        guard let (point, label) = pointerTarget(for: step) else { return }
        await companion.move(to: mapping.screenPoint(fromFramePoint: point), label: label)
    }

    private func pointerTarget(for step: Step) -> (CGPoint, String)? {
        switch step {
        case .click(let point): return (point, "click")
        case .doubleClick(let point): return (point, "double click")
        case .rightClick(let point): return (point, "right click")
        case .drag(let from, _): return (from, "drag")
        case .scroll(let point, _, _): return (point, "scroll")
        case .movePointer(let point): return (point, "move")
        default: return nil
        }
    }
}

private final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func run(_ body: () -> Void) {
        lock.lock()
        if done {
            lock.unlock()
            return
        }
        done = true
        lock.unlock()
        body()
    }
}
