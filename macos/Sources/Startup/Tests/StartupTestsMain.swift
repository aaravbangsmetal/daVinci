import CoreGraphics
import Foundation
import Metal

@MainActor
private final class Reporter {
    var failures = 0
    var checks = 0

    func check(_ name: String, _ condition: Bool, _ detail: @autoclosure () -> String = "") {
        checks += 1
        if condition {
            print("ok: \(name)")
        } else {
            let extra = detail()
            print("FAIL: \(name)\(extra.isEmpty ? "" : " — \(extra)")")
            failures += 1
        }
    }
}

private struct TestFrame: Equatable {
    let text: String
}

private final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: Int] = [:]
    private var flags: [String: Bool] = [:]

    func bump(_ key: String) {
        lock.lock()
        storage[key, default: 0] += 1
        lock.unlock()
    }

    func count(_ key: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return storage[key, default: 0]
    }

    func set(_ key: String, _ value: Bool) {
        lock.lock()
        flags[key] = value
        lock.unlock()
    }

    func flag(_ key: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return flags[key, default: false]
    }
}

private func waitFor(_ semaphore: DispatchSemaphore) async {
    await withCheckedContinuation { continuation in
        DispatchQueue.global().async {
            semaphore.wait()
            continuation.resume()
        }
    }
}

@main
struct StartupTestsMain {
    @MainActor
    static func main() async {
        let reporter = Reporter()
        await runHostTests(reporter: reporter)
        await runPipelineCacheTests(reporter: reporter)
        await runMetalBackendTests(reporter: reporter)

        if reporter.failures == 0 {
            print("all \(reporter.checks) startup tests passed")
            exit(0)
        }
        print("\(reporter.failures) of \(reporter.checks) startup test(s) failed")
        exit(1)
    }

    @MainActor
    private static func runHostTests(reporter: Reporter) async {
        let recorder = Recorder()
        let started = DispatchSemaphore(value: 0)
        let proceed = DispatchSemaphore(value: 0)
        var swaps = 0

        let host = StartupRendererHost<TestFrame, StartupBackend<TestFrame>>(
            coreTextDraw: { _, _ in recorder.bump("coreText") },
            metalBackend: {
                recorder.set("offMain", !Thread.isMainThread)
                started.signal()
                proceed.wait()
                return StartupBackend { _, _ in recorder.bump("metal") }
            }
        )
        host.onPhaseChange = { swaps += 1 }

        host.draw(TestFrame(text: "first"), in: CGRect(x: 0, y: 0, width: 8, height: 8))
        reporter.check("first frame draws with CoreText", recorder.count("coreText") == 1)
        reporter.check("first frame does not wait for preparation", !host.firstFrameWaitedForPreparation)
        reporter.check("first frame stays on CoreText", host.phase == .coreText)
        reporter.check("first frame did not draw Metal", recorder.count("metal") == 0)
        reporter.check("preparation is in flight", host.isPreparing)

        await waitFor(started)
        reporter.check("preparation runs off the main thread", recorder.flag("offMain"))
        reporter.check("preparation did not swap early", host.phase == .coreText)
        reporter.check("preparation did not draw Metal early", recorder.count("metal") == 0)

        proceed.signal()
        await host.waitForPreparation()
        reporter.check("phase becomes Metal only after preparation", host.phase == .metal)
        reporter.check("swap runs once", host.backendSwaps == 1 && swaps == 1)

        host.draw(TestFrame(text: "second"), in: CGRect(x: 0, y: 0, width: 8, height: 8))
        reporter.check("later frames use Metal", recorder.count("metal") == 1)
        reporter.check("CoreText stops after the swap", recorder.count("coreText") == 1)
        reporter.check("host does not report a wait", !host.firstFrameWaitedForPreparation)

        // A second launch with a failing factory keeps CoreText forever.
        let failureRecorder = Recorder()
        var failureSwaps = 0
        let failingHost = StartupRendererHost<TestFrame, StartupBackend<TestFrame>>(
            coreTextDraw: { _, _ in failureRecorder.bump("coreText") },
            metalBackend: { nil }
        )
        failingHost.onPhaseChange = { failureSwaps += 1 }
        failingHost.draw(TestFrame(text: "a"), in: .zero)
        await failingHost.waitForPreparation()
        reporter.check("failed preparation reports Metal unavailable", failingHost.phase == .metalUnavailable)
        failingHost.draw(TestFrame(text: "b"), in: .zero)
        reporter.check("CoreText keeps drawing after failure", failureRecorder.count("coreText") == 2)
        reporter.check("failed preparation never swaps", failingHost.backendSwaps == 0)
        reporter.check("failed preparation notifies once", failureSwaps == 1)

        // Starting preparation twice must not build two backends.
        let once = Recorder()
        let onceHost = StartupRendererHost<TestFrame, StartupBackend<TestFrame>>(
            coreTextDraw: { _, _ in },
            metalBackend: {
                once.bump("factory")
                return StartupBackend { _, _ in }
            }
        )
        onceHost.startPreparation()
        onceHost.startPreparation()
        await onceHost.waitForPreparation()
        onceHost.startPreparation()
        reporter.check("preparation starts once", once.count("factory") == 1)

        // Two-phase: a prepared resource the builder rejects must keep CoreText
        // and must not present a half-built backend.
        let builderRecorder = Recorder()
        let builderHost = StartupRendererHost<TestFrame, Int>(
            coreTextDraw: { _, _ in builderRecorder.bump("coreText") },
            prepareMetal: { 7 },
            metalBackend: { _ in nil }
        )
        builderHost.draw(TestFrame(text: "a"), in: .zero)
        await builderHost.waitForPreparation()
        builderHost.draw(TestFrame(text: "b"), in: .zero)
        reporter.check("builder failure reports Metal unavailable", builderHost.phase == .metalUnavailable)
        reporter.check("builder failure keeps CoreText", builderRecorder.count("coreText") == 2)
        reporter.check("builder failure never swaps", builderHost.backendSwaps == 0)
    }

    /// Exercises the real P8.3 renderer through the two-phase startup seam: the
    /// pipeline is prepared away from the main actor, the renderer is assembled
    /// on it, and only then does the host swap away from CoreText.
    @MainActor
    private static func runMetalBackendTests(reporter: Reporter) async {
        guard MTLCreateSystemDefaultDevice() != nil else {
            reporter.check(
                "startup: real Metal backend",
                true,
                "skipped: MTLCreateSystemDefaultDevice returned nil"
            )
            return
        }

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("davinci-startup-real-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let archiveURL = directory.appendingPathComponent("pipelines.metalarchive")

        // Warm/cold behaviour must hold for the real shader, not only the
        // small test pipeline.
        let coldArchive = directory.appendingPathComponent("cold.metalarchive")
        let cold = StartupMetalBackend.prepare(archiveURL: coldArchive)()
        reporter.check("startup: cold real pipeline prepares", cold != nil)
        reporter.check(
            "startup: cold real pipeline did not load an archive",
            cold?.loadedExistingArchive == false
        )
        let warm = StartupMetalBackend.prepare(archiveURL: coldArchive)()
        reporter.check(
            "startup: warm real pipeline loads the archive",
            warm?.loadedExistingArchive == true
        )
        if #available(macOS 15.0, *) {
            reporter.check(
                "startup: warm real pipeline uses cached functions",
                warm?.usedCachedArchive == true
            )
        }

        let reference = CoreTextTerminalRenderer()
        let catalog = FontCatalog()
        let atlas = GlyphAtlas(rasterizer: CoreTextGlyphRasterizer(catalog: catalog))
        let metrics = reference.metrics
        let row = TerminalRow(cells: (0..<4).map { _ in
            TerminalCell(
                text: "A",
                foreground: .rgb(r: 255, g: 255, b: 255),
                background: .rgb(r: 0, g: 0, b: 0)
            )
        })
        let frame = TerminalFrame(
            columns: 4,
            rows: 1,
            screenRows: [row],
            cursor: TerminalCursor(column: 0, row: 0)
        )
        let bounds = CGRect(
            x: 0,
            y: 0,
            width: 4 * metrics.cellWidth,
            height: metrics.cellHeight
        )

        let recorder = Recorder()
        let host = StartupMetalBackend.makeHost(
            reference: reference,
            catalog: catalog,
            atlas: atlas,
            archiveURL: archiveURL,
            coreTextDraw: { _, _ in
                recorder.set("coreTextMain", Thread.isMainThread)
                recorder.bump("coreText")
            },
            metalDraw: { renderer, frame, bounds in
                recorder.set("metalMain", Thread.isMainThread)
                guard let bitmap = renderer.render(frame, in: bounds) else { return }
                recorder.bump("metal")
                recorder.set("hasPixels", bitmap.width > 0 && bitmap.height > 0)
            }
        )
        host.onPhaseChange = { recorder.bump("phase") }

        host.draw(frame, in: bounds)
        reporter.check("startup: first frame draws CoreText", recorder.count("coreText") == 1)
        reporter.check("startup: first frame runs on the main actor", recorder.flag("coreTextMain"))
        reporter.check("startup: first frame does not wait for Metal", !host.firstFrameWaitedForPreparation)
        reporter.check("startup: first frame stays on CoreText", host.phase == .coreText)
        reporter.check("startup: first frame drew no Metal", recorder.count("metal") == 0)

        await host.waitForPreparation()
        reporter.check("startup: real backend prepared", host.phase == .metal)
        reporter.check("startup: swap notifies exactly once", recorder.count("phase") == 1)
        reporter.check("startup: swap did not draw before the next frame", recorder.count("metal") == 0)

        host.draw(frame, in: bounds)
        reporter.check("startup: later frame uses the real renderer", recorder.count("metal") == 1)
        reporter.check("startup: real renderer runs on the main actor", recorder.flag("metalMain"))
        reporter.check("startup: real renderer produced a frame", recorder.flag("hasPixels"))
        reporter.check("startup: host swapped once", host.backendSwaps == 1)
        reporter.check("startup: CoreText stopped after the swap", recorder.count("coreText") == 1)
    }

    @MainActor
    private static func runPipelineCacheTests(reporter: Reporter) async {
        guard let device = MTLCreateSystemDefaultDevice() else {
            reporter.check("Metal device is available", false, "no system default device")
            return
        }

        let source = """
        #include <metal_stdlib>
        using namespace metal;
        vertex float4 startup_vertex(uint id [[vertex_id]]) {
            float2 positions[3] = {
                float2(-1.0, -3.0),
                float2(-1.0, 1.0),
                float2(3.0, 1.0)
            };
            return float4(positions[id], 0.0, 1.0);
        }
        fragment float4 startup_fragment() {
            return float4(1.0, 1.0, 1.0, 1.0);
        }
        """

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("davinci-startup-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let archiveURL = directory.appendingPathComponent("pipelines.metalarchive")

        do {
            let first = MetalPipelineCache(device: device, archiveURL: archiveURL)
            let firstResult = try first.makeRenderPipeline(
                source: source,
                vertexFunction: "startup_vertex",
                fragmentFunction: "startup_fragment",
                pixelFormat: .bgra8Unorm
            )
            reporter.check("cold pipeline builds", true)
            reporter.check("cold pipeline had no archive", !firstResult.loadedExistingArchive)
            reporter.check("cold pipeline did not use the archive", !firstResult.usedCachedArchive)
            reporter.check(
                "cold pipeline is measured",
                firstResult.elapsedMilliseconds >= 0,
                "\(firstResult.elapsedMilliseconds) ms"
            )
            reporter.check("archive was written", FileManager.default.fileExists(atPath: archiveURL.path))

            let second = MetalPipelineCache(device: device, archiveURL: archiveURL)
            let secondResult = try second.makeRenderPipeline(
                source: source,
                vertexFunction: "startup_vertex",
                fragmentFunction: "startup_fragment",
                pixelFormat: .bgra8Unorm
            )
            reporter.check("warm pipeline loads the archive", secondResult.loadedExistingArchive)
            if #available(macOS 15.0, *) {
                reporter.check("warm pipeline uses cached functions", secondResult.usedCachedArchive)
            }
            try verifyOffscreenDraw(pipeline: secondResult.pipeline, device: device, reporter: reporter)
        } catch {
            reporter.check("pipeline preparation succeeds", false, "\(error)")
        }

        // A corrupt archive must be discarded, not block drawing.
        do {
            try Data("not a metal archive".utf8).write(to: archiveURL)
            let cache = MetalPipelineCache(device: device, archiveURL: archiveURL)
            _ = try cache.makeRenderPipeline(
                source: source,
                vertexFunction: "startup_vertex",
                fragmentFunction: "startup_fragment",
                pixelFormat: .bgra8Unorm
            )
            reporter.check("corrupt archive recovers", true)
            reporter.check(
                "corrupt archive is replaced",
                FileManager.default.fileExists(atPath: archiveURL.path)
            )
        } catch {
            reporter.check("corrupt archive recovers", false, "\(error)")
        }

        // An unwritable cache location must not prevent the pipeline.
        do {
            let blocker = directory.appendingPathComponent("blocked")
            try Data("file".utf8).write(to: blocker)
            let unwritable = blocker.appendingPathComponent("pipelines.metalarchive")
            let cache = MetalPipelineCache(device: device, archiveURL: unwritable)
            _ = try cache.makeRenderPipeline(
                source: source,
                vertexFunction: "startup_vertex",
                fragmentFunction: "startup_fragment",
                pixelFormat: .bgra8Unorm
            )
            reporter.check("unwritable archive keeps drawing", true)
        } catch {
            reporter.check("unwritable archive keeps drawing", false, "\(error)")
        }

        // Missing functions and bad source report structured errors.
        do {
            let cache = MetalPipelineCache(device: device, archiveURL: nil)
            _ = try cache.makeRenderPipeline(
                source: source,
                vertexFunction: "missing_vertex",
                fragmentFunction: "startup_fragment",
                pixelFormat: .bgra8Unorm
            )
            reporter.check("missing function fails", false, "expected an error")
        } catch let error as MetalPipelineCacheError {
            reporter.check("missing function fails", error == .functionMissing("missing_vertex"))
        } catch {
            reporter.check("missing function fails", false, "\(error)")
        }

        do {
            let cache = MetalPipelineCache(device: device, archiveURL: nil)
            _ = try cache.makeRenderPipeline(
                source: "this is not metal",
                vertexFunction: "startup_vertex",
                fragmentFunction: "startup_fragment",
                pixelFormat: .bgra8Unorm
            )
            reporter.check("bad source fails", false, "expected an error")
        } catch is MetalPipelineCacheError {
            reporter.check("bad source fails", true)
        } catch {
            reporter.check("bad source fails", false, "\(error)")
        }
    }

    @MainActor
    private static func verifyOffscreenDraw(
        pipeline: any MTLRenderPipelineState,
        device: any MTLDevice,
        reporter: Reporter
    ) throws {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: 4,
            height: 4,
            mipmapped: false
        )
        descriptor.usage = [.renderTarget]
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor),
              let queue = device.makeCommandQueue(),
              let command = queue.makeCommandBuffer()
        else {
            reporter.check("offscreen Metal frame draws", false, "Metal objects unavailable")
            return
        }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(
            red: 0,
            green: 0,
            blue: 0,
            alpha: 1
        )
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else {
            reporter.check("offscreen Metal frame draws", false, "no render encoder")
            return
        }
        encoder.setRenderPipelineState(pipeline)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        command.commit()
        command.waitUntilCompleted()

        var pixel = [UInt8](repeating: 0, count: 4)
        texture.getBytes(
            &pixel,
            bytesPerRow: 4 * 4,
            from: MTLRegionMake2D(1, 1, 1, 1),
            mipmapLevel: 0
        )
        let drewWhite = pixel[0] > 240 && pixel[1] > 240 && pixel[2] > 240
        reporter.check(
            "offscreen Metal frame draws",
            drewWhite,
            "pixel \(pixel)"
        )
    }
}
