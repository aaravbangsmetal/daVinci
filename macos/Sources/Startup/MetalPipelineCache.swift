import Foundation
import Metal

public enum MetalPipelineCacheError: Error, Equatable, CustomStringConvertible {
    case libraryUnavailable(String)
    case functionMissing(String)
    case pipelineUnavailable(String)

    public var description: String {
        switch self {
        case .libraryUnavailable(let detail): "Metal library unavailable: \(detail)"
        case .functionMissing(let name): "Metal function missing: \(name)"
        case .pipelineUnavailable(let detail): "Metal pipeline unavailable: \(detail)"
        }
    }
}

/// A render pipeline plus whether its functions came from the persisted binary
/// archive on this launch. `elapsedMilliseconds` covers library/pipeline work
/// from the point preparation was requested, not app launch.
public struct PreparedMetalPipeline {
    public let pipeline: any MTLRenderPipelineState
    public let usedCachedArchive: Bool
    public let loadedExistingArchive: Bool
    public let elapsedMilliseconds: Double

    public init(
        pipeline: any MTLRenderPipelineState,
        usedCachedArchive: Bool,
        loadedExistingArchive: Bool,
        elapsedMilliseconds: Double
    ) {
        self.pipeline = pipeline
        self.usedCachedArchive = usedCachedArchive
        self.loadedExistingArchive = loadedExistingArchive
        self.elapsedMilliseconds = elapsedMilliseconds
    }
}

/// Builds render pipelines away from the main actor and persists Apple's
/// `MTLBinaryArchive` beside the app's state. The archive supplements Metal's
/// per-app cache, so a second launch can skip pipeline compilation even when
/// the OS cache was cleared.
///
/// A release build may also ship a compiled `.metallib`; pass its URL as
/// `libraryURL`. When that file is absent or unreadable, the source fallback
/// keeps development builds working. A corrupt or unwritable archive is never
/// fatal: the pipeline still compiles and the launch proceeds.
///
/// The cache serialises its own archive state. Pipeline creation is intended to
/// run on the one background preparation task per launch.
public final class MetalPipelineCache: @unchecked Sendable {
    private let device: any MTLDevice
    private let archiveURL: URL?
    private let libraryURL: URL?
    private let lock = NSLock()
    private var archive: (any MTLBinaryArchive)?
    private var archiveAttempted = false
    private var loadedExistingArchive = false

    public init(
        device: any MTLDevice,
        archiveURL: URL?,
        libraryURL: URL? = nil
    ) {
        self.device = device
        self.archiveURL = archiveURL
        self.libraryURL = libraryURL
    }

    public func makeRenderPipeline(
        source: String,
        vertexFunction: String,
        fragmentFunction: String,
        pixelFormat: MTLPixelFormat,
        sampleCount: Int = 1,
        configure: ((MTLRenderPipelineDescriptor) -> Void)? = nil
    ) throws -> PreparedMetalPipeline {
        let start = DispatchTime.now().uptimeNanoseconds
        lock.lock()
        defer { lock.unlock() }

        let existingArchive = loadArchiveLocked()
        // Only a previously written archive can serve cached functions; an
        // empty archive created for this launch cannot.
        let cacheArchive = loadedExistingArchive ? existingArchive : nil
        let library = try makeLibrary(source: source)

        var usedCachedArchive = false
        let vertex = try makeFunction(
            named: vertexFunction,
            in: library,
            archive: cacheArchive,
            usedCachedArchive: &usedCachedArchive
        )
        let fragment = try makeFunction(
            named: fragmentFunction,
            in: library,
            archive: cacheArchive,
            usedCachedArchive: &usedCachedArchive
        )

        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = "daVinci terminal"
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragment
        descriptor.rasterSampleCount = sampleCount
        descriptor.colorAttachments[0].pixelFormat = pixelFormat
        // The caller supplies blend state so the cached pipeline is byte-for-
        // byte the one the draw path expects, not a plain replacement.
        configure?(descriptor)
        if let existingArchive {
            descriptor.binaryArchives = [existingArchive]
        }

        let pipeline: any MTLRenderPipelineState
        do {
            pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        } catch {
            // A stale archive must not break drawing. Retry without it.
            descriptor.binaryArchives = []
            usedCachedArchive = false
            do {
                pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
            } catch {
                throw MetalPipelineCacheError.pipelineUnavailable(
                    String(describing: error)
                )
            }
        }

        if let existingArchive {
            persist(archive: existingArchive, descriptor: descriptor)
        }

        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        return PreparedMetalPipeline(
            pipeline: pipeline,
            usedCachedArchive: usedCachedArchive,
            loadedExistingArchive: loadedExistingArchive,
            elapsedMilliseconds: elapsed
        )
    }

    private func makeLibrary(source: String) throws -> any MTLLibrary {
        if let libraryURL,
           FileManager.default.fileExists(atPath: libraryURL.path) {
            do {
                return try device.makeLibrary(URL: libraryURL)
            } catch {
                // Fall through to source so a stale release library cannot
                // prevent the development path from launching.
            }
        }
        do {
            return try device.makeLibrary(source: source, options: nil)
        } catch {
            throw MetalPipelineCacheError.libraryUnavailable(
                String(describing: error)
            )
        }
    }

    private func makeFunction(
        named name: String,
        in library: any MTLLibrary,
        archive: (any MTLBinaryArchive)?,
        usedCachedArchive: inout Bool
    ) throws -> any MTLFunction {
        if let archive, #available(macOS 15.0, *) {
            let descriptor = MTLFunctionDescriptor()
            descriptor.name = name
            descriptor.binaryArchives = [archive]
            descriptor.options = [.failOnBinaryArchiveMiss]
            if let function = try? library.makeFunction(descriptor: descriptor) {
                usedCachedArchive = true
                return function
            }
        }
        guard let function = library.makeFunction(name: name) else {
            throw MetalPipelineCacheError.functionMissing(name)
        }
        return function
    }

    private func loadArchiveLocked() -> (any MTLBinaryArchive)? {
        if archiveAttempted { return archive }
        archiveAttempted = true
        guard let archiveURL else { return nil }

        let descriptor = MTLBinaryArchiveDescriptor()
        if FileManager.default.fileExists(atPath: archiveURL.path) {
            descriptor.url = archiveURL
            do {
                archive = try device.makeBinaryArchive(descriptor: descriptor)
                loadedExistingArchive = true
                return archive
            } catch {
                // Corrupt archives are discarded so the next prepare can write
                // a fresh one. Drawing does not depend on this succeeding.
                try? FileManager.default.removeItem(at: archiveURL)
            }
        }

        descriptor.url = nil
        archive = try? device.makeBinaryArchive(descriptor: descriptor)
        return archive
    }

    private func persist(
        archive: any MTLBinaryArchive,
        descriptor: MTLRenderPipelineDescriptor
    ) {
        guard let archiveURL else { return }
        do {
            try archive.addRenderPipelineFunctions(descriptor: descriptor)
        } catch {
            return
        }

        let directory = archiveURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory),
              isDirectory.boolValue
        else { return }

        let temporary = directory.appendingPathComponent(
            archiveURL.lastPathComponent + ".\(UUID().uuidString).tmp"
        )
        do {
            try archive.serialize(to: temporary)
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            return
        }

        if FileManager.default.fileExists(atPath: archiveURL.path) {
            do {
                _ = try FileManager.default.replaceItemAt(
                    archiveURL,
                    withItemAt: temporary
                )
                return
            } catch {
                try? FileManager.default.removeItem(at: temporary)
                return
            }
        }
        try? FileManager.default.moveItem(at: temporary, to: archiveURL)
    }
}
