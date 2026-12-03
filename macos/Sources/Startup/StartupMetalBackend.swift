import CoreGraphics
import Foundation
import Metal

/// Everything Metal needs to draw, built on a preparation task. The renderer
/// assembles its main-actor textures and planner from this; it never compiles
/// a shader itself on the startup path.
public struct StartupMetalResource: @unchecked Sendable {
    public let device: any MTLDevice
    public let commandQueue: any MTLCommandQueue
    public let pipeline: any MTLRenderPipelineState
    public let usedCachedArchive: Bool
    public let loadedExistingArchive: Bool
    public let elapsedMilliseconds: Double

    public init(
        device: any MTLDevice,
        commandQueue: any MTLCommandQueue,
        pipeline: any MTLRenderPipelineState,
        usedCachedArchive: Bool,
        loadedExistingArchive: Bool,
        elapsedMilliseconds: Double
    ) {
        self.device = device
        self.commandQueue = commandQueue
        self.pipeline = pipeline
        self.usedCachedArchive = usedCachedArchive
        self.loadedExistingArchive = loadedExistingArchive
        self.elapsedMilliseconds = elapsedMilliseconds
    }
}

/// Wires the P8.5 startup host to the real P8.3 renderer.
///
/// `prepare` runs off the main actor: it creates the device and command queue,
/// then compiles the instanced-quad pipeline through `MetalPipelineCache`, which
/// persists an `MTLBinaryArchive`. It never touches AppKit or the CoreText
/// reference. `makeBackend` runs on the main actor and only assembles a
/// `MetalTerminalRenderer` around the finished pipeline, so the swap cannot
/// stall the first frame on shader work.
public enum StartupMetalBackend {
    /// Default persistent archive beside the app's state.
    public static func defaultArchiveURL(
        appName: String = "daVinci",
        fileManager: FileManager = .default
    ) -> URL? {
        guard let base = fileManager.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first else { return nil }
        return base
            .appendingPathComponent(appName, isDirectory: true)
            .appendingPathComponent("terminal-pipelines.metalarchive")
    }

    public static func prepare(
        archiveURL: URL?,
        libraryURL: URL? = nil
    ) -> StartupPreparation<StartupMetalResource> {
        {
            guard let device = MTLCreateSystemDefaultDevice(),
                  let queue = device.makeCommandQueue()
            else { return nil }

            let cache = MetalPipelineCache(
                device: device,
                archiveURL: archiveURL,
                libraryURL: libraryURL
            )
            do {
                let prepared = try cache.makeRenderPipeline(
                    source: MetalTerminalShader.source,
                    vertexFunction: MetalTerminalShader.vertexFunction,
                    fragmentFunction: MetalTerminalShader.fragmentFunction,
                    pixelFormat: .bgra8Unorm,
                    configure: MetalTerminalShader.configure
                )
                return StartupMetalResource(
                    device: device,
                    commandQueue: queue,
                    pipeline: prepared.pipeline,
                    usedCachedArchive: prepared.usedCachedArchive,
                    loadedExistingArchive: prepared.loadedExistingArchive,
                    elapsedMilliseconds: prepared.elapsedMilliseconds
                )
            } catch {
                // A renderer without a pipeline has nothing to present, so the
                // host keeps CoreText for this launch.
                return nil
            }
        }
    }

    /// Build the draw backend on the main actor from a prepared resource.
    /// `draw` receives the ready renderer; a display layer supplies the pass
    /// or drawable it presents into.
    @MainActor
    public static func makeBackend(
        resource: StartupMetalResource,
        reference: CoreTextTerminalRenderer,
        catalog: FontCatalog,
        atlas: GlyphAtlas,
        pixelScale: CGFloat = 1,
        draw: @escaping @MainActor (MetalTerminalRenderer, TerminalFrame, CGRect) -> Void
    ) -> StartupBackend<TerminalFrame>? {
        guard let renderer = MetalTerminalRenderer(
            device: resource.device,
            commandQueue: resource.commandQueue,
            pipeline: resource.pipeline,
            reference: reference,
            catalog: catalog,
            atlas: atlas,
            pixelScale: pixelScale
        ) else { return nil }

        return StartupBackend { frame, bounds in
            draw(renderer, frame, bounds)
        }
    }

    /// Build a host that draws `coreTextDraw` until the prepared renderer can
    /// take over, then calls `metalDraw` for every subsequent frame.
    @MainActor
    public static func makeHost(
        reference: CoreTextTerminalRenderer,
        catalog: FontCatalog,
        atlas: GlyphAtlas,
        pixelScale: CGFloat = 1,
        archiveURL: URL?,
        libraryURL: URL? = nil,
        coreTextDraw: @escaping StartupBackend<TerminalFrame>.Draw,
        metalDraw: @escaping @MainActor (MetalTerminalRenderer, TerminalFrame, CGRect) -> Void
    ) -> StartupRendererHost<TerminalFrame, StartupMetalResource> {
        StartupRendererHost(
            coreTextDraw: coreTextDraw,
            prepareMetal: prepare(archiveURL: archiveURL, libraryURL: libraryURL),
            metalBackend: { resource in
                makeBackend(
                    resource: resource,
                    reference: reference,
                    catalog: catalog,
                    atlas: atlas,
                    pixelScale: pixelScale,
                    draw: metalDraw
                )
            }
        )
    }
}
