import CoreGraphics
import Foundation

/// A target named in a step: an Accessibility element `#N` or a frame point.
public enum StepTarget: Equatable, Sendable {
    case element(Int)
    case point(CGPoint)
}

/// Where a `run` step opens its pane.
public enum StepSplit: String, Equatable, Sendable {
    case right
    case down
    case tab
}

/// One line in the step grammar (docs/agents.md#steps). P21.1 owns the
/// parser, the gate and the show verbs; the other tasks execute these cases.
public enum Step: Equatable, Sendable {
    // daVinci
    case doAction(id: String, pane: String?)
    case set(key: String, value: String)
    case run(command: String, split: StepSplit?)
    case send(pane: String, text: String)
    case read(pane: String)

    // Apps
    case open(String)
    case press(element: Int)
    case focus(element: Int)
    case typeInto(element: Int, text: String)
    case click(CGPoint)
    case doubleClick(CGPoint)
    case rightClick(CGPoint)
    case drag(from: CGPoint, to: CGPoint)
    case scroll(at: CGPoint, dx: Double, dy: Double)
    case key(String)
    case typeText(String)
    case wait(milliseconds: Int)
    case holdMouse
    case releaseMouse
    case movePointer(CGPoint)

    // Show and talk
    case say(String)
    case answer(text: String, anchor: SurfaceAnchor)
    case point(target: StepTarget, label: String?)
    case circle(target: StepTarget, radius: Double)
    case highlight(target: StepTarget, size: CGSize)
    case box(target: StepTarget, size: CGSize?, label: String?)
    case arrow(from: StepTarget, to: StepTarget?, label: String?)
    case step(number: Int, target: StepTarget, label: String?)
    case note(target: StepTarget?, text: String)
    case edit(id: String, change: SurfaceChange)
    case move(id: String, anchor: SurfaceAnchor)
    case pin(id: String)
    case erase(id: String)
    case clear
    case ask(String)
    case done(String)
}

/// An incremental parser: feed chunks of model text in, get each complete
/// step line out as soon as it ends. P21.1 fills the body.
public struct StepParser: Sendable {
    public init() {}

    public mutating func feed(_ text: String) -> [Step] {
        _ = text
        return []
    }

    public mutating func finish() -> [Step] {
        return []
    }

    public static func parse(_ line: String) -> Step? {
        _ = line
        return nil
    }
}

/// The gate's decision for one step.
public enum GateVerdict: Equatable, Sendable {
    case allow
    case confirm(reason: String)
    case deny(reason: String)
}

/// What the gate knows about the current turn.
public struct GateContext: Equatable, Sendable {
    public var personRequest: String?
    public var driveEnabled: Bool
    public var elements: [Element]
    public var paneProgram: String?
    public var paneAtPrompt: Bool

    public init(
        personRequest: String? = nil,
        driveEnabled: Bool = false,
        elements: [Element] = [],
        paneProgram: String? = nil,
        paneAtPrompt: Bool = true
    ) {
        self.personRequest = personRequest
        self.driveEnabled = driveEnabled
        self.elements = elements
        self.paneProgram = paneProgram
        self.paneAtPrompt = paneAtPrompt
    }
}

/// The rule-based safety gate. P21.1 fills the rules; the skeleton allows.
public enum Gate {
    public static func check(_ step: Step, context: GateContext) -> GateVerdict {
        _ = (step, context)
        return .allow
    }
}
