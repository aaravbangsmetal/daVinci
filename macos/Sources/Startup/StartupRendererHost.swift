import CoreGraphics
import Foundation

/// Which backend produced the most recent frame.
public enum StartupRenderPhase: String, Equatable, Sendable {
    /// The CoreText reference path is drawing while Metal prepares.
    case coreText
    /// A prepared Metal backend owns drawing.
    case metal
    /// Metal preparation failed; CoreText keeps drawing for this launch.
    case metalUnavailable
}

/// A prepared draw backend. Construction and shader work happen away from the
/// main actor; `draw` runs on the main actor because it presents into AppKit.
public struct StartupBackend<Frame>: @unchecked Sendable {
    public typealias Draw = @MainActor (Frame, CGRect) -> Void

    public let draw: Draw

    public init(draw: @escaping Draw) {
        self.draw = draw
    }
}

/// Builds a backend that is already able to draw its first frame. Returning
/// `nil` reports a preparation failure and leaves CoreText in charge. The host
/// runs this off the main actor, so it must not touch views or AppKit state.
public typealias StartupBackendFactory<Frame> = @Sendable () -> StartupBackend<Frame>?

/// Work that can run off the main actor, such as compiling a Metal pipeline.
/// The result is `Sendable` so the host can carry it back to the main actor.
public typealias StartupPreparation<Resource: Sendable> = @Sendable () -> Resource?

/// Turns a prepared resource into a draw backend. This runs on the main actor
/// because the real renderer owns AppKit-facing state; it must not compile
/// shaders, so it only assembles objects the preparation step already built.
public typealias StartupBackendBuilder<Frame, Resource: Sendable> =
    @MainActor (Resource) -> StartupBackend<Frame>?

/// Switches from the CoreText reference renderer to Metal without exposing an
/// unprepared frame. The first draw always uses CoreText and starts Metal
/// preparation in the background; later draws use Metal only after the
/// preparation has finished and the builder has produced a complete backend.
///
/// The host never queues frames. It is the caller's job to request a new frame
/// after `onPhaseChange`; that frame is the first one Metal presents.
@MainActor
public final class StartupRendererHost<Frame, Resource: Sendable> {
    public typealias Draw = StartupBackend<Frame>.Draw

    private let coreText: StartupBackend<Frame>
    private let prepareMetal: StartupPreparation<Resource>
    private let buildMetal: StartupBackendBuilder<Frame, Resource>
    private var metal: StartupBackend<Frame>?
    private var preparation: Task<Void, Never>?
    private var preparationStarted = false
    private var preparationFinished = false
    private var drewFirstFrame = false

    public private(set) var phase: StartupRenderPhase = .coreText
    public private(set) var coreTextFrames = 0
    public private(set) var metalFrames = 0
    /// True if the first frame could not be drawn before preparation finished.
    /// A correct host keeps this false on every launch.
    public private(set) var firstFrameWaitedForPreparation = false
    /// Number of backend swaps. A launch swaps at most once.
    public private(set) var backendSwaps = 0

    /// Called on the main actor after a successful or failed swap. Request one
    /// new frame from here so the first Metal frame replaces the CoreText one.
    public var onPhaseChange: (() -> Void)?

    /// Two-phase initialiser for a real backend. Preparation runs off the main
    /// actor and produces a sendable resource; the builder then assembles the
    /// renderer on the main actor without doing shader work.
    public init(
        coreTextDraw: @escaping Draw,
        prepareMetal: @escaping StartupPreparation<Resource>,
        metalBackend: @escaping StartupBackendBuilder<Frame, Resource>
    ) {
        self.coreText = StartupBackend(draw: coreTextDraw)
        self.prepareMetal = prepareMetal
        self.buildMetal = metalBackend
    }

    /// Convenience initialiser for a backend that needs no separate main-actor
    /// assembly, such as a fake in tests or a fully prepared renderer.
    public convenience init(
        coreTextDraw: @escaping Draw,
        metalBackend: @escaping StartupBackendFactory<Frame>
    ) where Resource == StartupBackend<Frame> {
        self.init(
            coreTextDraw: coreTextDraw,
            prepareMetal: metalBackend,
            metalBackend: { $0 }
        )
    }

    public var isPreparing: Bool {
        preparationStarted && !preparationFinished
    }

    public var isPreparationFinished: Bool {
        preparationFinished
    }

    /// Draw one frame. The first call starts preparation without awaiting it,
    /// so the frame never waits on shader or pipeline compilation.
    public func draw(_ frame: Frame, in bounds: CGRect) {
        if !drewFirstFrame {
            drewFirstFrame = true
            startPreparation()
            // `startPreparation` only schedules work; it cannot complete inside
            // this call, so a non-CoreText phase here would be a bug.
            if phase != .coreText {
                firstFrameWaitedForPreparation = true
            }
        }

        if let metal {
            metal.draw(frame, bounds)
            metalFrames += 1
        } else {
            coreText.draw(frame, bounds)
            coreTextFrames += 1
        }
    }

    /// Begin preparing Metal if it has not started. Safe to call more than once.
    public func startPreparation() {
        guard !preparationStarted else { return }
        preparationStarted = true
        let prepare = prepareMetal
        preparation = Task { @MainActor [weak self] in
            let resource = await Task.detached(priority: .userInitiated) {
                prepare()
            }.value
            self?.finishPreparation(resource)
        }
    }

    /// Await the current preparation attempt. Tests use this; production draws
    /// while it runs. A failed attempt leaves CoreText drawing.
    public func waitForPreparation() async {
        await preparation?.value
    }

    private func finishPreparation(_ resource: Resource?) {
        guard !preparationFinished else { return }
        preparationFinished = true
        preparation = nil

        guard let resource, let backend = buildMetal(resource) else {
            phase = .metalUnavailable
            onPhaseChange?()
            return
        }
        metal = backend
        phase = .metal
        backendSwaps += 1
        onPhaseChange?()
    }
}
