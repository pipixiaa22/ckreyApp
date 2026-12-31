import CoreGraphics
import CoreVideo
import Metal

/// One compositor per export. Quartz and Core Text keep drawing in the same
/// Rec.709 document space. The GPU reads those pixels directly, blends the
/// two shots and writes both planes of the encoder's IOSurface in one pass.
final class FilmMetal {
    struct Unavailable: Error {}

    final class Surface {
        let pixels: MTLBuffer
        let context: CGContext
        var revision = 0
        private var view: MTLTexture?

        func texture() throws -> MTLTexture {
            if let view { return view }
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm,
                width: context.width, height: context.height, mipmapped: false)
            desc.storageMode = .shared
            desc.usage = .shaderRead
            guard let texture = pixels.makeTexture(descriptor: desc, offset: 0, bytesPerRow: context.bytesPerRow)
            else { throw Unavailable() }
            view = texture
            return texture
        }

        init(device: MTLDevice, size: CGSize) throws {
            let width = Int(size.width), height = Int(size.height)
            guard width.isMultiple(of: 2), height.isMultiple(of: 2) else { throw Unavailable() }
            let alignment = max(64, device.minimumLinearTextureAlignment(for: .bgra8Unorm))
            let stride = ((width * 4 + alignment - 1) / alignment) * alignment
            guard let buffer = device.makeBuffer(length: stride * height, options: .storageModeShared),
                let canvas = CGContext(
                    data: buffer.contents(), width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: stride, space: FilmFrames.videoSpace,
                    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            else { throw Unavailable() }
            pixels = buffer
            context = canvas
            canvas.translateBy(x: 0, y: CGFloat(height))
            canvas.scaleBy(x: 1, y: -1)
            canvas.interpolationQuality = .high
            canvas.setLineJoin(.round)
            canvas.setLineCap(.round)
        }
    }

    private let queue: MTLCommandQueue
    private let pipeline: MTLComputePipelineState
    private let cache: CVMetalTextureCache
    private let library: MTLLibrary
    private lazy var cameraPipeline: MTLComputePipelineState? = {
        guard let function = library.makeFunction(name: "composeCamera") else { return nil }
        return try? queue.device.makeComputePipelineState(function: function)
    }()
    private weak var previous: Surface?
    private var previousCamera: FilmProjection?
    private var revision = 0

    init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
            let library = try? device.makeLibrary(source: Self.source, options: nil),
            let function = library.makeFunction(name: "compose"),
            let pipeline = try? device.makeComputePipelineState(function: function)
        else { return nil }
        var textures: CVMetalTextureCache?
        guard CVMetalTextureCacheCreate(nil, nil, device, nil, &textures) == kCVReturnSuccess,
            let textures else { return nil }
        self.queue = queue
        self.library = library
        self.pipeline = pipeline
        cache = textures
    }

    func surface(size: CGSize) throws -> Surface {
        try Surface(device: queue.device, size: size)
    }

    private func plane(_ buffer: CVPixelBuffer, _ index: Int, _ format: MTLPixelFormat) throws -> CVMetalTexture {
        var texture: CVMetalTexture?
        let result = CVMetalTextureCacheCreateTextureFromImage(
            nil, cache, buffer, nil, format, CVPixelBufferGetWidthOfPlane(buffer, index),
            CVPixelBufferGetHeightOfPlane(buffer, index), index, &texture)
        guard result == kCVReturnSuccess, let texture else { throw Unavailable() }
        return texture
    }

    /// The command and output are owned by this request until completion.
    /// The CGImage provider then keeps the shared buffer alive for SwiftUI.
    struct Preview {
        let command: MTLCommandBuffer
        let output: MTLBuffer
        let width: Int
        let height: Int
        let stride: Int

        func image(isolation: isolated (any Actor)? = #isolation) async throws -> CGImage {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                command.addCompletedHandler { buffer in
                    if buffer.status == .completed { continuation.resume() }
                    else { continuation.resume(throwing: Unavailable()) }
                }
                command.commit()
            }
            try Task.checkCancellation()
            let info = Unmanaged.passRetained(output as AnyObject)
            guard let provider = CGDataProvider(dataInfo: info.toOpaque(), data: output.contents(),
                    size: stride * height, releaseData: { ptr, _, _ in
                        if let ptr { Unmanaged<AnyObject>.fromOpaque(ptr).release() }
                    }) else {
                info.release()
                throw Unavailable()
            }
            let alpha = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            guard let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                    bytesPerRow: stride, space: FilmFrames.videoSpace, bitmapInfo: CGBitmapInfo(rawValue: alpha),
                    provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else {
                throw Unavailable()
            }
            return image
        }
    }

    private lazy var previewPipeline: MTLComputePipelineState? = {
        guard let function = library.makeFunction(name: "previewCamera") else { return nil }
        return try? queue.device.makeComputePipelineState(function: function)
    }()

    private func parameters(_ projection: FilmProjection?, size: CGSize) -> (SIMD4<Float>, SIMD4<Float>) {
        let r = projection?.frame ?? CGRect(origin: .zero, size: size)
        let mapping = SIMD4<Float>(Float(r.minX), Float(r.minY), 1 / Float(r.width), 1 / Float(r.height))
        var matte = SIMD4<Float>(0, 0, 0, 1)
        if let color = projection?.matte.ink.converted(to: FilmFrames.videoSpace, intent: .defaultIntent, options: nil),
           let components = color.components, components.count >= 3 {
            let alpha = Float(color.alpha)
            matte = .init(Float(components[0]) * alpha, Float(components[1]) * alpha, Float(components[2]) * alpha, alpha)
        }
        return (mapping, matte)
    }

    func preview(_ surface: Surface, at projection: FilmProjection, size: CGSize) throws -> Preview {
        let w = Int(size.width), h = Int(size.height)
        let alignment = max(64, queue.device.minimumLinearTextureAlignment(for: .bgra8Unorm))
        let stride = ((w * 4 + alignment - 1) / alignment) * alignment
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        desc.storageMode = .shared
        desc.usage = .shaderWrite
        let input = try surface.texture()
        guard let output = queue.device.makeBuffer(length: stride * h, options: .storageModeShared),
              let result = output.makeTexture(descriptor: desc, offset: 0, bytesPerRow: stride),
              let pipeline = previewPipeline, let command = queue.makeCommandBuffer(),
              let encoder = command.makeComputeCommandEncoder() else { throw Unavailable() }
        var (mapping, matte) = parameters(projection, size: size)
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(input, index: 0)
        encoder.setTexture(result, index: 1)
        encoder.setBytes(&mapping, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
        encoder.setBytes(&matte, length: MemoryLayout<SIMD4<Float>>.stride, index: 1)
        let x = pipeline.threadExecutionWidth
        let y = min(8, pipeline.maxTotalThreadsPerThreadgroup / x)
        encoder.dispatchThreadgroups(.init(width: (w + x - 1) / x, height: (h + y - 1) / y, depth: 1),
                                     threadsPerThreadgroup: .init(width: x, height: y, depth: 1))
        encoder.endEncoding()
        return Preview(command: command, output: output, width: w, height: h, stride: stride)
    }

    /// A nil result means that the writer can resubmit the last immutable
    /// buffer at a new presentation time. Never overwrite an in-flight frame.
    func render(_ page: Surface, next: Surface?, amount: CGFloat, black: Bool, pool: CVPixelBufferPool,
                camera: FilmProjection? = nil, following: FilmProjection? = nil) async throws
        -> CVPixelBuffer?
    {
        if next == nil, previous === page, revision == page.revision, previousCamera == camera { return nil }
        let moving = camera != nil || following != nil
        if !moving, let next, next.context.width != page.context.width || next.context.height != page.context.height {
            throw Unavailable()
        }
        var raw: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &raw) == kCVReturnSuccess, let buffer = raw,
            CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            moving || (CVPixelBufferGetWidth(buffer) == page.context.width && CVPixelBufferGetHeight(buffer) == page.context.height)
        else { throw Unavailable() }
        let y = try plane(buffer, 0, .r8Unorm)
        let uv = try plane(buffer, 1, .rg8Unorm)
        guard let luma = CVMetalTextureGetTexture(y), let chroma = CVMetalTextureGetTexture(uv),
            let command = queue.makeCommandBuffer(), let encoder = command.makeComputeCommandEncoder()
        else { throw Unavailable() }

        var stride = UInt32(page.context.bytesPerRow / 4)
        // Premultiplied source-over for dissolves. Fade through opaque black
        // uses the same two endpoints but only one contributes at any instant.
        var weights = black
            ? SIMD2<Float>(max(0, 1 - 2 * Float(amount)), max(0, 2 * Float(amount) - 1))
            : SIMD2<Float>(1, Float(amount))
        let selected: MTLComputePipelineState
        if moving {
            guard let cameraPipeline else { throw Unavailable() }
            selected = cameraPipeline
            let output = CGSize(width: luma.width, height: luma.height)
            func bind(_ surface: Surface, _ position: FilmProjection?, _ index: Int) throws {
                var (mapping, matte) = parameters(position, size: output)
                encoder.setBytes(&mapping, length: MemoryLayout<SIMD4<Float>>.stride, index: index)
                encoder.setBytes(&matte, length: MemoryLayout<SIMD4<Float>>.stride, index: index == 0 ? 2 : 4)
                encoder.setTexture(try surface.texture(), index: index + 2)
            }
            try bind(page, camera, 0)
            try bind(next ?? page, following, 1)
        } else {
            selected = pipeline
            encoder.setBuffer(page.pixels, offset: 0, index: 0)
            encoder.setBuffer((next ?? page).pixels, offset: 0, index: 1)
            encoder.setBytes(&stride, length: MemoryLayout<UInt32>.size, index: 2)
        }
        encoder.setComputePipelineState(selected)
        encoder.setBytes(&weights, length: MemoryLayout<SIMD2<Float>>.size, index: 3)
        encoder.setTexture(luma, index: 0)
        encoder.setTexture(chroma, index: 1)
        let width = selected.threadExecutionWidth
        let height = min(8, selected.maxTotalThreadsPerThreadgroup / width)
        encoder.dispatchThreadgroups(
            MTLSize(width: (chroma.width + width - 1) / width, height: (chroma.height + height - 1) / height, depth: 1),
            threadsPerThreadgroup: MTLSize(width: width, height: height, depth: 1))
        encoder.endEncoding()
        // Do not reuse either mutable Quartz surface until the GPU has
        // finished reading it. The writer can consume earlier NV12 frames.
        defer { withExtendedLifetime((y, uv, page, next)) {} }
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            command.addCompletedHandler { completed in
                if completed.status == .completed { done.resume() }
                else { done.resume(throwing: Unavailable()) }
            }
            command.commit()
        }
        try Task.checkCancellation()
        previous = next == nil ? page : nil
        previousCamera = camera
        revision = page.revision
        return buffer
    }

    private static let source = """
        #include <metal_stdlib>
        using namespace metal;

        kernel void compose(device const uchar4 *a [[buffer(0)]],
                            device const uchar4 *b [[buffer(1)]],
                            constant uint &stride [[buffer(2)]],
                            constant float2 &weights [[buffer(3)]],
                            texture2d<float, access::write> y [[texture(0)]],
                            texture2d<float, access::write> uv [[texture(1)]],
                            uint2 block [[thread_position_in_grid]]) {
            if (block.x >= uv.get_width() || block.y >= uv.get_height()) return;
            constexpr float3 rec709(0.2126f, 0.7152f, 0.0722f);
            float3 sum = 0;
            // A thread owns one 2x2 block and its single interleaved CbCr pair.
            for (uint i = 0; i < 4; ++i) {
                uint2 p = block * 2 + uint2(i & 1, i >> 1);
                uint offset = p.y * stride + p.x;
                float3 rgb = float3(a[offset].bgr) * (weights.x / 255.0f);
                if (weights.y > 0) {
                    float4 over = float4(b[offset]) * (weights.y / 255.0f);
                    rgb = rgb * (1.0f - over.a) + over.bgr;
                }
                float l = dot(rgb, rec709);
                y.write(float4((16.0f + 219.0f * l) / 255.0f), p);
                sum += rgb;
            }
            float3 mean = sum * 0.25f;
            float2 diff = mean.br - dot(mean, rec709);
            float2 cbcr = (128.0f + 112.0f * diff / (1.0f - rec709.br)) / 255.0f;
            uv.write(float4(cbcr, 0, 1), block);
        }

        inline float4 samplePage(texture2d<float> image, float2 point, float4 map, float4 matte) {
            constexpr sampler linear(coord::normalized, address::clamp_to_edge, filter::linear);
            float2 coordinate = (point - map.xy) * map.zw;
            if (any(coordinate < 0.0f) || any(coordinate >= 1.0f)) return matte;
            return image.sample(linear, coordinate);
        }

        kernel void previewCamera(texture2d<float> image [[texture(0)]],
                                  texture2d<float, access::write> output [[texture(1)]],
                                  constant float4 &map [[buffer(0)]],
                                  constant float4 &matte [[buffer(1)]],
                                  uint2 p [[thread_position_in_grid]]) {
            if (p.x >= output.get_width() || p.y >= output.get_height()) return;
            output.write(samplePage(image, float2(p) + 0.5f, map, matte), p);
        }

        // Apply the two independent camera transforms before the dissolve,
        // then convert to video range. No extra full-size BGRA output.
        kernel void composeCamera(constant float4 &mapA [[buffer(0)]],
                                  constant float4 &mapB [[buffer(1)]],
                                  constant float4 &matteA [[buffer(2)]],
                                  constant float2 &weights [[buffer(3)]],
                                  constant float4 &matteB [[buffer(4)]],
                                  texture2d<float, access::write> y [[texture(0)]],
                                  texture2d<float, access::write> uv [[texture(1)]],
                                  texture2d<float> a [[texture(2)]],
                                  texture2d<float> b [[texture(3)]],
                                  uint2 block [[thread_position_in_grid]]) {
            if (block.x >= uv.get_width() || block.y >= uv.get_height()) return;
            constexpr float3 rec709(0.2126f, 0.7152f, 0.0722f);
            float3 sum = 0;
            for (uint i = 0; i < 4; ++i) {
                uint2 p = block * 2 + uint2(i & 1, i >> 1);
                float2 position = float2(p) + 0.5f;
                float3 rgb = samplePage(a, position, mapA, matteA).rgb * weights.x;
                if (weights.y > 0) {
                    float4 over = samplePage(b, position, mapB, matteB) * weights.y;
                    rgb = rgb * (1.0f - over.a) + over.rgb;
                }
                y.write(float4((16.0f + 219.0f * dot(rgb, rec709)) / 255.0f), p);
                sum += rgb;
            }
            float3 mean = sum * 0.25f;
            float2 diff = mean.br - dot(mean, rec709);
            float2 cbcr = (128.0f + 112.0f * diff / (1.0f - rec709.br)) / 255.0f;
            uv.write(float4(cbcr, 0, 1), block);
        }
        """
}
