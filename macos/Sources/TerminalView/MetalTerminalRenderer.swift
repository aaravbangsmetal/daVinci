import CoreGraphics
import Foundation
import Metal

/// One offscreen frame. Pixel order is BGRA, matching the render target so a
/// caller can compare bytes with another `.bgra8Unorm` source.
public struct MetalBitmap: Sendable {
    public var width: Int
    public var height: Int
    public var pixels: [UInt8]

    public init(width: Int, height: Int, pixels: [UInt8]) {
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    public var bytesPerRow: Int { width * 4 }
}

/// The instanced-quad shader and the pipeline state it needs. Kept outside the
/// main-actor renderer so P8.5 can compile the pipeline on a preparation task
/// and hand the finished state to the renderer without touching shaders on the
/// main thread.
public enum MetalTerminalShader {
    public static let vertexFunction = "quad_vertex"
    public static let fragmentFunction = "quad_fragment"

    public static func makePipelineDescriptor(
        vertexFunction: any MTLFunction,
        fragmentFunction: any MTLFunction
    ) -> MTLRenderPipelineDescriptor {
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertexFunction
        descriptor.fragmentFunction = fragmentFunction
        configure(descriptor)
        return descriptor
    }

    /// Colour attachment state shared by every path so a pipeline compiled by
    /// `MetalPipelineCache` matches the one the renderer used to build itself.
    public static func configure(_ descriptor: MTLRenderPipelineDescriptor) {
        let attachment = descriptor.colorAttachments[0]
        attachment?.pixelFormat = .bgra8Unorm
        attachment?.isBlendingEnabled = true
        attachment?.rgbBlendOperation = .add
        attachment?.alphaBlendOperation = .add
        attachment?.sourceRGBBlendFactor = .sourceAlpha
        attachment?.sourceAlphaBlendFactor = .one
        attachment?.destinationRGBBlendFactor = .oneMinusSourceAlpha
        attachment?.destinationAlphaBlendFactor = .oneMinusSourceAlpha
    }

    public static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct Instance {
        float2 origin;
        float2 size;
        float4 color;
        float4 texture;
        int page;
        uint flags;
    };

    struct Uniforms {
        float2 viewport;
        float pixelScale;
        float coverageBias;
    };

    struct VertexOut {
        float4 position [[position]];
        float2 uv;
        float4 color;
        uint flags;
    };

    vertex VertexOut quad_vertex(
        uint vertexID [[vertex_id]],
        uint instanceID [[instance_id]],
        constant Instance *instances [[buffer(0)]],
        constant Uniforms &uniforms [[buffer(1)]]
    ) {
        Instance instance = instances[instanceID];
        float2 corner = float2(float(vertexID & 1u), float(vertexID >> 1u));
        float2 pixel = (instance.origin + corner * instance.size) * uniforms.pixelScale;
        float2 clip = float2(
            pixel.x / uniforms.viewport.x * 2.0 - 1.0,
            1.0 - pixel.y / uniforms.viewport.y * 2.0
        );
        VertexOut out;
        out.position = float4(clip, 0.0, 1.0);
        out.uv = instance.texture.xy + corner * instance.texture.zw;
        out.color = instance.color;
        out.flags = instance.flags;
        return out;
    }

    fragment float4 quad_fragment(
        VertexOut in [[stage_in]],
        texture2d<float> grayscale [[texture(0)]],
        texture2d<float> colorPage [[texture(1)]],
        constant Uniforms &uniforms [[buffer(1)]]
    ) {
        if ((in.flags & 1u) == 0u) {
            return in.color;
        }
        constexpr sampler nearestSampler(filter::nearest, address::clamp_to_edge);
        constexpr sampler linearSampler(filter::linear, address::clamp_to_edge);
        bool nearest = (in.flags & 4u) != 0u;
        if ((in.flags & 2u) != 0u) {
            float4 sample = nearest
                ? colorPage.sample(nearestSampler, in.uv)
                : colorPage.sample(linearSampler, in.uv);
            float3 rgb = sample.a > 0.0 ? sample.rgb / sample.a : float3(0.0);
            return float4(rgb, sample.a);
        }
        float alpha = nearest
            ? grayscale.sample(nearestSampler, in.uv).r
            : grayscale.sample(linearSampler, in.uv).r;
        // `terminal.font.thickness`: the quadratic window fixes 0 and 1, so
        // solid stems stay solid and holes stay clear while edges move.
        if ((in.flags & 8u) == 0u) {
            alpha = clamp(
                alpha + uniforms.coverageBias * 4.0 * alpha * (1.0 - alpha),
                0.0,
                1.0
            );
        }
        return float4(in.color.rgb, in.color.a * alpha);
    }
    """
}

/// Instanced Metal draw path. It owns the draw planner and one pipeline; the
/// P8.2 atlas is injected and uploaded as one texture per live page.
///
/// Every frame is built from the planner's row cache. Encoding walks the
/// ordered instance list and issues one instanced draw per untextured run or
/// per atlas page, so the draw order is exactly the list order without
/// requiring a texture array or argument buffer.
@MainActor
public final class MetalTerminalRenderer {
    public let device: any MTLDevice
    public let commandQueue: any MTLCommandQueue
    public let pipeline: any MTLRenderPipelineState
    public let planner: InstancedDrawPlanner
    public let atlas: GlyphAtlas

    private struct UploadedPage {
        var revision: UInt64
        var texture: any MTLTexture
    }

    private var pageTextures: [Int: UploadedPage] = [:]
    private var fallbackGray: any MTLTexture
    private var fallbackColor: any MTLTexture

    private struct Uniforms {
        var viewport: SIMD2<Float>
        var pixelScale: Float
        var coverageBias: Float
    }

    /// Build a renderer with an atlas that rasterizes through CoreText. The
    /// caller can pass a prebuilt atlas when it needs a different rasterizer.
    public convenience init?(
        reference: CoreTextTerminalRenderer,
        catalog: FontCatalog,
        pixelScale: CGFloat = 1
    ) {
        let atlas = GlyphAtlas(rasterizer: CoreTextGlyphRasterizer(catalog: catalog))
        self.init(
            reference: reference,
            catalog: catalog,
            atlas: atlas,
            pixelScale: pixelScale
        )
    }

    public convenience init?(
        reference: CoreTextTerminalRenderer,
        catalog: FontCatalog,
        atlas: GlyphAtlas,
        pixelScale: CGFloat = 1
    ) {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue()
        else { return nil }

        let library: any MTLLibrary
        do {
            library = try device.makeLibrary(source: MetalTerminalShader.source, options: nil)
        } catch {
            return nil
        }
        guard let vertex = library.makeFunction(name: MetalTerminalShader.vertexFunction),
              let fragment = library.makeFunction(name: MetalTerminalShader.fragmentFunction)
        else { return nil }

        let descriptor = MetalTerminalShader.makePipelineDescriptor(
            vertexFunction: vertex,
            fragmentFunction: fragment
        )
        guard let pipeline = try? device.makeRenderPipelineState(descriptor: descriptor)
        else { return nil }

        self.init(
            device: device,
            commandQueue: queue,
            pipeline: pipeline,
            reference: reference,
            catalog: catalog,
            atlas: atlas,
            pixelScale: pixelScale
        )
    }

    /// Build a renderer from a pipeline compiled elsewhere. P8.5 compiles the
    /// pipeline on a preparation task and reaches this initialiser only after
    /// it is ready, so constructing the renderer never waits for shaders.
    public init?(
        device: any MTLDevice,
        commandQueue: any MTLCommandQueue,
        pipeline: any MTLRenderPipelineState,
        reference: CoreTextTerminalRenderer,
        catalog: FontCatalog,
        atlas: GlyphAtlas,
        pixelScale: CGFloat = 1
    ) {
        guard MemoryLayout<GPUInstance>.stride == 64 else { return nil }
        guard let gray = Self.makeFallbackTexture(device: device, format: .r8Unorm, value: 0),
              let color = Self.makeFallbackTexture(device: device, format: .bgra8Unorm, value: 255)
        else { return nil }

        self.device = device
        self.commandQueue = commandQueue
        self.pipeline = pipeline
        self.atlas = atlas
        self.fallbackGray = gray
        self.fallbackColor = color
        self.planner = InstancedDrawPlanner(
            reference: reference,
            catalog: catalog,
            atlas: atlas,
            pixelScale: pixelScale
        )
        syncAtlasTextures()
    }

    public func build(_ frame: TerminalFrame, in bounds: CGRect) -> DrawList {
        planner.build(frame, in: bounds)
    }

    /// Apply a light or dark theme before the next build. Every cached row
    /// depends on the palette, so the row cache is discarded rather than
    /// partially updated.
    public func apply(theme variant: TerminalThemeVariant) {
        apply(TerminalTheme.palette(for: variant))
    }

    public func apply(_ palette: TerminalPalette) {
        guard planner.reference.palette != palette else { return }
        planner.reference.palette = palette
        planner.invalidate()
    }

    /// Render one frame into an offscreen BGRA texture and read it back. Used
    /// by the P7.1 pixel comparison and by diagnostics; the app encodes
    /// straight into its drawable with `encode(_:into:)`.
    public func render(
        _ frame: TerminalFrame,
        in bounds: CGRect,
        pixelScale: CGFloat? = nil
    ) -> MetalBitmap? {
        render(build(frame, in: bounds), pixelScale: pixelScale)
    }

    public func render(_ list: DrawList, pixelScale: CGFloat? = nil) -> MetalBitmap? {
        let scale = max(0.5, pixelScale ?? planner.pixelScale)
        let width = max(1, Int((list.bounds.width * scale).rounded()))
        let height = max(1, Int((list.bounds.height * scale).rounded()))

        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .managed
        guard let target = device.makeTexture(descriptor: descriptor) else { return nil }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        let background = list.background.color
        pass.colorAttachments[0].clearColor = MTLClearColor(
            red: Double(background.x),
            green: Double(background.y),
            blue: Double(background.z),
            alpha: Double(background.w)
        )

        guard let command = commandQueue.makeCommandBuffer(),
              let encoder = command.makeRenderCommandEncoder(descriptor: pass)
        else { return nil }
        encode(list, into: encoder, pixelScale: scale, viewport: CGSize(width: width, height: height))
        encoder.endEncoding()

        if let blit = command.makeBlitCommandEncoder() {
            blit.synchronize(resource: target)
            blit.endEncoding()
        }
        command.commit()
        command.waitUntilCompleted()

        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes { buffer in
            target.getBytes(
                buffer.baseAddress!,
                bytesPerRow: width * 4,
                from: MTLRegionMake2D(0, 0, width, height),
                mipmapLevel: 0
            )
        }
        return MetalBitmap(width: width, height: height, pixels: pixels)
    }

    /// Append the draw list to an existing render pass. `viewport` is in
    /// pixels; instance origins are in points and are scaled on the GPU.
    public func encode(
        _ list: DrawList,
        into encoder: any MTLRenderCommandEncoder,
        pixelScale: CGFloat? = nil,
        viewport: CGSize? = nil
    ) {
        let scale = max(0.5, pixelScale ?? planner.pixelScale)
        let view = viewport ?? CGSize(
            width: list.bounds.width * scale,
            height: list.bounds.height * scale
        )
        syncAtlasTextures()

        let all = list.allInstances
        guard !all.isEmpty else { return }
        let instances = all.map(GPUInstance.init)
        let length = instances.count * MemoryLayout<GPUInstance>.stride
        guard let buffer = device.makeBuffer(
            bytes: instances,
            length: length,
            options: .storageModeShared
        ) else { return }

        var uniforms = Uniforms(
            viewport: SIMD2<Float>(Float(view.width), Float(view.height)),
            pixelScale: Float(scale),
            coverageBias: TerminalFontThickness.bias(
                for: planner.reference.font.thicknessPercent
            )
        )
        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)

        var start = 0
        let stride = MemoryLayout<GPUInstance>.stride
        while start < instances.count {
            let group = groupKey(all[start])
            var end = start + 1
            while end < instances.count && groupKey(all[end]) == group {
                end += 1
            }
            bind(page: group, to: encoder)
            encoder.setVertexBuffer(buffer, offset: start * stride, index: 0)
            encoder.drawPrimitives(
                type: .triangleStrip,
                vertexStart: 0,
                vertexCount: 4,
                instanceCount: end - start
            )
            start = end
        }
    }

    /// -1 means untextured; otherwise it is an atlas page id.
    private func groupKey(_ instance: DrawInstance) -> Int {
        instance.isTextured ? Int(instance.page) : -1
    }

    private func bind(page: Int, to encoder: any MTLRenderCommandEncoder) {
        if page < 0 {
            encoder.setFragmentTexture(fallbackGray, index: 0)
            encoder.setFragmentTexture(fallbackColor, index: 1)
            return
        }
        let texture = pageTextures[page]?.texture
        encoder.setFragmentTexture(texture ?? fallbackGray, index: 0)
        encoder.setFragmentTexture(texture ?? fallbackColor, index: 1)
    }

    // MARK: - Textures

    private func syncAtlasTextures() {
        let live = Set(atlas.pageIDs())
        let stale = pageTextures.keys.filter { !live.contains($0) }
        for id in stale {
            pageTextures.removeValue(forKey: id)
        }

        for id in live {
            guard let info = atlas.pageInfo(id: id),
                  let revision = atlas.pageRevision(id: id)
            else { continue }
            if let existing = pageTextures[id],
               existing.revision == revision,
               existing.texture.width == info.width,
               existing.texture.height == info.height {
                continue
            }
            guard let snapshot = atlas.pageSnapshot(id: id) else { continue }

            if let existing = pageTextures[id],
               existing.texture.width == snapshot.width,
               existing.texture.height == snapshot.height {
                upload(snapshot, into: existing.texture)
                pageTextures[id] = UploadedPage(revision: revision, texture: existing.texture)
                continue
            }

            let format: MTLPixelFormat = snapshot.format == .r8 ? .r8Unorm : .bgra8Unorm
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: format,
                width: snapshot.width,
                height: snapshot.height,
                mipmapped: false
            )
            descriptor.usage = .shaderRead
            descriptor.storageMode = .managed
            guard let texture = device.makeTexture(descriptor: descriptor) else { continue }
            upload(snapshot, into: texture)
            pageTextures[id] = UploadedPage(revision: revision, texture: texture)
        }
    }

    private func upload(_ page: AtlasPageSnapshot, into texture: any MTLTexture) {
        var pixels = page.pixels
        pixels.withUnsafeMutableBytes { buffer in
            texture.replace(
                region: MTLRegionMake2D(0, 0, page.width, page.height),
                mipmapLevel: 0,
                withBytes: buffer.baseAddress!,
                bytesPerRow: page.width * page.format.bytesPerPixel
            )
        }
    }

    private static func makeFallbackTexture(
        device: any MTLDevice,
        format: MTLPixelFormat,
        value: UInt8
    ) -> (any MTLTexture)? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: format,
            width: 1,
            height: 1,
            mipmapped: false
        )
        descriptor.usage = .shaderRead
        descriptor.storageMode = .managed
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        let bytesPerPixel = format == .r8Unorm ? 1 : 4
        var pixel = [UInt8](repeating: value, count: bytesPerPixel)
        pixel.withUnsafeMutableBytes { buffer in
            texture.replace(
                region: MTLRegionMake2D(0, 0, 1, 1),
                mipmapLevel: 0,
                withBytes: buffer.baseAddress!,
                bytesPerRow: bytesPerPixel
            )
        }
        return texture
    }

}
