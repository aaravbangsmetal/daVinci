import Foundation

/// The lifecycle of one Ask request.
public enum AskState: String, Equatable, Sendable {
    case idle
    case listening
    case instant
    case planning
    case acting
    case confirming
    case done
    case stopped
}

/// What the app knows about a request. P20.5 fills the loop in; the skeleton
/// exposes the surface the other Ask tasks call.
@MainActor
public final class AskSession {
    public static let shared = AskSession()

    public var state: AskState {
        get { AskLoop.shared.state }
        // Tests and the panel reset the visible state between runs.
        set { AskLoop.shared.state = newValue }
    }

    public init(state: AskState = .idle) {
        _ = state
    }

    /// Submit a final transcript or typed request.
    @discardableResult
    public func submit(text: String) -> UInt64 {
        AskLoop.shared.submit(text: text)
    }

    /// Receive a partial transcript while the person is still speaking.
    public func partial(_ text: String) {
        AskLoop.shared.partial(text)
    }

    /// Cancel the current request and release anything it holds.
    public func stop() {
        AskLoop.shared.stop()
        AskPanelState.shared.noteStopped()
    }

    /// Open the typed Ask surface at the pointer. Wired to the `ask` action.
    public func openTyped() {
        AskPanelController.shared.openTyped()
    }
}

/// One turn sent to a brain provider.
public struct BrainTurn: Sendable {
    public var request: String
    public var state: JSONValue
    public var steps: [Step]
    public var results: [StepOutcome]
    public var notes: [String]
    public var elements: [Element]?
    public var frame: Frame?

    public init(
        request: String,
        state: JSONValue = .object([:]),
        steps: [Step] = [],
        results: [StepOutcome] = [],
        notes: [String] = [],
        elements: [Element]? = nil,
        frame: Frame? = nil
    ) {
        self.request = request
        self.state = state
        self.steps = steps
        self.results = results
        self.notes = notes
        self.elements = elements
        self.frame = frame
    }
}

/// A model route that streams step lines for one turn.
public protocol BrainProvider: Sendable {
    func stream(_ turn: BrainTurn) -> AsyncThrowingStream<String, Error>
    func stop() async
}

/// The line transport between a provider and its `davinci brain` relay.
public protocol BrainTransport: Sendable {
    func send(_ line: String) async throws
    func receive() -> AsyncThrowingStream<String, Error>
    func close()
}

/// Stable identifiers the brain window uses on the daemon.
public enum AskBrain {
    /// The daemon window title that holds the brain relay. Sessions hides any
    /// window with this title.
    public static let windowTitle = "Ask daVinci Brain"
}
