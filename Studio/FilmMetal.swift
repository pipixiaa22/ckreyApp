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

        init(device: MTLDevice, size: CGSize) throws {
            let width = Int(size.width), height = Int(size.height)
            guard width.isMultiple(of: 2), height.isMultiple(of: 2) else { throw Unavailable() }
            let stride = (width * 4 + 63) & ~63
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
    private weak var previous: Surface?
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

    /// A nil result means that the writer can resubmit the last immutable
    /// buffer at a new presentation time. Never overwrite an in-flight frame.
    func render(_ page: Surface, next: Surface?, amount: CGFloat, black: Bool, pool: CVPixelBufferPool) async throws
        -> CVPixelBuffer?
    {
        if next == nil, previous === page, revision == page.revision { return nil }
        if let next, next.context.width != page.context.width || next.context.height != page.context.height {
            throw Unavailable()
        }
        var raw: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &raw) == kCVReturnSuccess, let buffer = raw,
            CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            CVPixelBufferGetWidth(buffer) == page.context.width, CVPixelBufferGetHeight(buffer) == page.context.height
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
        encoder.setComputePipelineState(pipeline)
        encoder.setBuffer(page.pixels, offset: 0, index: 0)
        encoder.setBuffer((next ?? page).pixels, offset: 0, index: 1)
        encoder.setBytes(&stride, length: MemoryLayout<UInt32>.size, index: 2)
        encoder.setBytes(&weights, length: MemoryLayout<SIMD2<Float>>.size, index: 3)
        encoder.setTexture(luma, index: 0)
        encoder.setTexture(chroma, index: 1)
        let width = pipeline.threadExecutionWidth
        let height = min(8, pipeline.maxTotalThreadsPerThreadgroup / width)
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
        """
}
