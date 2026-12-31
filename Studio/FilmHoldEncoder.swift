import AVFoundation
import VideoToolbox

/// For local fixed-cadence exports. A CAVLC P slice with every macroblock skipped
/// references the preceding reconstruction with zero motion. No missing
/// timestamps or repeated IDRs. Only renumber single-reference P slices
/// with a known header. Reject unrecognised parameter sets.
final class FilmHoldEncoder {
    struct Unsupported: Error {}
    private let session: VTCompressionSession
    private let interval = 120
    private var format: CMFormatDescription?
    private var syntax: Syntax?
    private var frameNum = 0
    private var order = 0
    private var lastKey = 0
    private let hevc: Bool
    private var skipBytes: [UInt8]?
    private static let duration = CMTime(value: 1, timescale: 30)

    static func make(width: Int, height: Int, bitrate: Int, codec: FilmCodec, pool: CVPixelBufferPool, moving: Bool) throws -> FilmHoldEncoder {
        let probe = try FilmHoldEncoder(width: width, height: height, bitrate: bitrate, codec: codec, moving: moving)
        try probe.prime(pool: pool)
        try probe.verifyHold(pool)
        let output = try FilmHoldEncoder(width: width, height: height, bitrate: bitrate, codec: codec, moving: moving)
        output.format = probe.format
        output.syntax = probe.syntax
        output.skipBytes = probe.skipBytes
        return output
    }

    private init(width: Int, height: Int, bitrate: Int, codec: FilmCodec, moving: Bool) throws {
        hevc = codec == .hevc
        var raw: VTCompressionSession?
        let spec = [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true] as CFDictionary
        guard VTCompressionSessionCreate(allocator: nil, width: Int32(width), height: Int32(height),
            codecType: hevc ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264, encoderSpecification: spec, imageBufferAttributes: nil,
            compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &raw) == noErr,
            let raw else { throw Unsupported() }
        session = raw
        var properties: [CFString: Any] = [
            kVTCompressionPropertyKey_RealTime: false,
            kVTCompressionPropertyKey_AllowFrameReordering: false,
            kVTCompressionPropertyKey_ProfileLevel: hevc ? kVTProfileLevel_HEVC_Main_AutoLevel : kVTProfileLevel_H264_Main_AutoLevel,
            kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality: true,
            kVTCompressionPropertyKey_AverageBitRate: bitrate,
            kVTCompressionPropertyKey_MaxKeyFrameInterval: interval,
            kVTCompressionPropertyKey_ExpectedFrameRate: 30,
            kVTCompressionPropertyKey_ColorPrimaries: kCVImageBufferColorPrimaries_ITU_R_709_2,
            kVTCompressionPropertyKey_TransferFunction: kCVImageBufferTransferFunction_ITU_R_709_2,
            kVTCompressionPropertyKey_YCbCrMatrix: kCVImageBufferYCbCrMatrix_ITU_R_709_2,
        ]
        // At 4K sparse changes otherwise cause the encoder to undershoot
        // its bit budget. A moving camera changes every pixel. In that case
        // let VideoToolbox control the rate instead of overriding quality.
        if !moving, max(width, height) >= 3840 && bitrate >= 8_000_000 {
            properties[kVTCompressionPropertyKey_Quality] = hevc ? 0.95 : 0.90
        }
        if hevc {
            properties[kVTCompressionPropertyKey_ReferenceBufferCount] = 1
        } else {
            properties[kVTCompressionPropertyKey_H264EntropyMode] = kVTH264EntropyMode_CAVLC
        }
        guard VTSessionSetProperties(raw, propertyDictionary: properties as CFDictionary) == noErr,
              VTCompressionSessionPrepareToEncodeFrames(raw) == noErr else { throw Unsupported() }
    }
    deinit { VTCompressionSessionInvalidate(session) }

    // The producer submits hardware work while the writer consumes the
    // preceding callback. Only the consumer touches format and slice state.
    private final class Encoded: @unchecked Sendable {
        let ready = DispatchSemaphore(value: 0)
        var sample: CMSampleBuffer?
    }

    // Ask this encoder for a zero-motion P picture. Restrict reuse to the
    // single-slice Main layout with an 11-bit order count, previous-picture
    // reference only, no temporal MVP and no reference index override.
    private func prime(pool: CVPixelBufferPool) throws {
        guard hevc else { return }
        var raw: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &raw) == noErr, let image = raw,
              CVPixelBufferLockBaseAddress(image, []) == noErr else { throw Unsupported() }
        for plane in 0..<2 {
            memset(CVPixelBufferGetBaseAddressOfPlane(image, plane)!, 128,
                   CVPixelBufferGetBytesPerRowOfPlane(image, plane) * CVPixelBufferGetHeightOfPlane(image, plane))
        }
        CVPixelBufferUnlockBaseAddress(image, [])
        for i in -2 ... -1 {
            let output = Encoded()
            let status = VTCompressionSessionEncodeFrame(session, imageBuffer: image,
                presentationTimeStamp: CMTime(value: Int64(i), timescale: 30), duration: Self.duration,
                frameProperties: nil, infoFlagsOut: nil) { status, _, sample in
                    if status == noErr { output.sample = sample }
                    output.ready.signal()
                }
            guard status == noErr, output.ready.wait(timeout: .now() + .seconds(1)) == .success,
                  let sample = output.sample, let block = CMSampleBufferGetDataBuffer(sample) else { throw Unsupported() }
            if i == -1 {
                format = CMSampleBufferGetFormatDescription(sample)
                let n = CMBlockBufferGetDataLength(block)
                guard n > 10 && n < 16384 else { throw Unsupported() }
                var bytes = [UInt8](repeating: 0, count: n)
                guard CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: n, destination: &bytes) == noErr,
                      bytes.prefix(4).reduce(0, { $0 << 8 | Int($1) }) == n - 4,
                      bytes[4...7].elementsEqual([2, 1, 0xd0, 1]), bytes[8] & 0xf2 == 0xa0 else { throw Unsupported() }
                skipBytes = bytes
            }
        }
    }

    private final class Decoded: @unchecked Sendable {
        var image: CVPixelBuffer?
    }

    /// Calibrate with this hardware/format, not saved device-specific data.
    /// Verify both planes of an independently decoded textured IDR and two
    /// held frames before accepting the encoder's neutral skip payload.
    private func verifyHold(_ pool: CVPixelBufferPool) throws {
        var raw: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &raw) == noErr, let image = raw,
              CVPixelBufferLockBaseAddress(image, []) == noErr else { throw Unsupported() }
        for plane in 0..<2 {
            let base = CVPixelBufferGetBaseAddressOfPlane(image, plane)!.assumingMemoryBound(to: UInt8.self)
            let stride = CVPixelBufferGetBytesPerRowOfPlane(image, plane)
            for y in 0..<CVPixelBufferGetHeightOfPlane(image, plane) {
                for x in 0..<CVPixelBufferGetWidth(image) {
                    base[y * stride + x] = UInt8(24 + ((x / 5 + y / 7 + (x * y) % 97) % 200))
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(image, [])
        let first = try prepare(image, at: 0, changed: true)()
        guard let format else { throw Unsupported() }
        var decoder: VTDecompressionSession?
        let attrs = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange] as CFDictionary
        guard VTDecompressionSessionCreate(allocator: nil, formatDescription: format, decoderSpecification: nil,
            imageBufferAttributes: attrs, outputCallback: nil, decompressionSessionOut: &decoder) == noErr,
            let decoder else { throw Unsupported() }
        defer { VTDecompressionSessionInvalidate(decoder) }
        func decoded(_ sample: CMSampleBuffer) throws -> CVPixelBuffer {
            let frame = Decoded()
            let status = VTDecompressionSessionDecodeFrame(decoder, sampleBuffer: sample, flags: [], infoFlagsOut: nil) {
                status, _, image, _, _ in
                if status == noErr { frame.image = image }
            }
            guard status == noErr, let image = frame.image, CVPixelBufferGetPlaneCount(image) == 2 else { throw Unsupported() }
            return image
        }
        let original = try decoded(first)
        guard CVPixelBufferLockBaseAddress(original, .readOnly) == noErr else { throw Unsupported() }
        defer { CVPixelBufferUnlockBaseAddress(original, .readOnly) }
        for i in 1...2 {
            let copy = try decoded(prepare(image, at: i, changed: false)())
            guard CVPixelBufferLockBaseAddress(copy, .readOnly) == noErr else { throw Unsupported() }
            defer { CVPixelBufferUnlockBaseAddress(copy, .readOnly) }
            for p in 0..<2 {
                let width = CVPixelBufferGetWidth(original)
                let rows = CVPixelBufferGetHeightOfPlane(original, p)
                let a = CVPixelBufferGetBytesPerRowOfPlane(original, p)
                let b = CVPixelBufferGetBytesPerRowOfPlane(copy, p)
                guard CVPixelBufferGetHeightOfPlane(copy, p) == rows, a >= width, b >= width,
                      let first = CVPixelBufferGetBaseAddressOfPlane(original, p),
                      let second = CVPixelBufferGetBaseAddressOfPlane(copy, p) else { throw Unsupported() }
                for y in 0..<rows where memcmp(first + y * a, second + y * b, width) != 0 {
                    throw Unsupported()
                }
            }
        }
    }

    func prepare(_ image: CVPixelBuffer, at index: Int, changed: Bool) throws -> () throws -> CMSampleBuffer {
        let pts = CMTime(value: Int64(index), timescale: 30)
        let force = index == 0 || index - lastKey >= interval
        if !force && !changed {
            return { [self] in
                guard let format else { throw Unsupported() }
                if var bytes = skipBytes {
                    order += 1
                    guard order < 256 else { throw Unsupported() }
                    bytes[7] = UInt8(order)
                    return try Self.packet(bytes, pts: pts, format: format)
                }
                guard let syntax else { throw Unsupported() }
                frameNum = (frameNum + 1) % (1 << syntax.frameBits)
                order = (order + 1) % (1 << syntax.orderBits)
                return try syntax.skip(frame: frameNum, order: order, pts: pts, format: format)
            }
        }
        if force { lastKey = index }
        let output = Encoded()
        let options = [kVTEncodeFrameOptionKey_ForceKeyFrame: force] as CFDictionary
        let status = VTCompressionSessionEncodeFrame(session, imageBuffer: image, presentationTimeStamp: pts,
            duration: Self.duration, frameProperties: options, infoFlagsOut: nil) { status, _, sample in
                if status == noErr { output.sample = sample }
                output.ready.signal()
            }
        guard status == noErr else { throw Unsupported() }
        return { [self] in
            guard output.ready.wait(timeout: .now() + .seconds(1)) == .success,
                  let sample = output.sample else { throw Unsupported() }
            return try accept(sample, force: force)
        }
    }

    private func accept(_ sample: CMSampleBuffer, force: Bool) throws -> CMSampleBuffer {
        guard let desc = CMSampleBufferGetFormatDescription(sample),
              let data = CMSampleBufferGetDataBuffer(sample) else { throw Unsupported() }
        if let format {
            guard CMFormatDescriptionEqual(format, otherFormatDescription: desc) else { throw Unsupported() }
        } else {
            syntax = try Syntax(desc)
            format = desc
        }
        if hevc {
            let length = CMBlockBufferGetDataLength(data)
            var pos = 0
            while pos + 9 <= length {
                var bytes = [UInt8](repeating: 0, count: 9)
                guard CMBlockBufferCopyDataBytes(data, atOffset: pos, dataLength: 9, destination: &bytes) == noErr
                else { throw Unsupported() }
                let n = bytes.prefix(4).reduce(0) { $0 << 8 | Int($1) }
                guard n >= 2, n + 4 <= length - pos else { throw Unsupported() }
                let kind = (bytes[4] >> 1) & 63
                if kind == 19 || kind == 20 {
                    order = 0
                    return sample
                }
                if kind == 1 {
                    guard !force, bytes[6] == 0xd0, bytes[8] & 0x92 == 0x80 else { throw Unsupported() }
                    guard pos == 0, pos + 4 + n == length, bytes[5] == 1 else { throw Unsupported() }
                    // DTS == PTS. Keep exactly the preceding picture in the
                    // reference set; the encoder never selects any other.
                    order += 1
                    guard order < 256 else { throw Unsupported() }
                    var copy = [UInt8](repeating: 0, count: length)
                    guard CMBlockBufferCopyDataBytes(data, atOffset: 0, dataLength: length, destination: &copy) == noErr
                    else { throw Unsupported() }
                    copy[7] = UInt8(order)
                    copy[8] = (copy[8] & 0x9f) | 0x20
                    return try Self.packet(copy, pts: sample.presentationTimeStamp, format: desc)
                }
                pos += 4 + n
            }
            throw Unsupported()
        }
        guard let syntax else { throw Unsupported() }
        let header = try syntax.picture(data)
        if force && !header.key { throw Unsupported() }
        if header.key {
            frameNum = header.frame
            order = header.order
            return sample
        }
        frameNum = (frameNum + 1) % (1 << syntax.frameBits)
        order = (order + 1) % (1 << syntax.orderBits)
        if header.frame == frameNum && header.order == order { return sample }
        return try syntax.renumber(data, frame: frameNum, order: order, pts: sample.presentationTimeStamp, format: desc)
    }

    private struct Bits {
        var bytes = [UInt8]()
        var cursor = 0
        init(_ nal: [UInt8] = []) {
            var zeros = 0
            for byte in nal.dropFirst() {
                if byte == 3 && zeros == 2 { zeros = 0; continue }
                zeros = byte == 0 ? zeros + 1 : 0
                bytes.append(byte)
            }
        }
        mutating func read(_ count: Int = 1) throws -> Int {
            guard count <= 31, cursor + count <= bytes.count * 8 else { throw Unsupported() }
            var value = 0
            for _ in 0..<count {
                value = value << 1 | Int((bytes[cursor / 8] >> (7 - cursor % 8)) & 1)
                cursor += 1
            }
            return value
        }
        mutating func ue() throws -> Int {
            var n = 0
            while try read() == 0 { n += 1; if n > 24 { throw Unsupported() } }
            return try (1 << n) - 1 + read(n)
        }
        mutating func put(_ value: Int, _ width: Int = 1) {
            for i in (0..<width).reversed() {
                if cursor % 8 == 0 { bytes.append(0) }
                bytes[cursor / 8] |= UInt8((value >> i) & 1) << (7 - cursor % 8)
                cursor += 1
            }
        }
        mutating func putUE(_ value: Int) {
            let width = Int.bitWidth - (value + 1).leadingZeroBitCount
            put(value + 1, 2 * width - 1)
        }
    }

    private struct Syntax {
        let frameBits: Int
        let orderBits: Int
        let blocks: Int
        let deblocking: Bool
        init(_ format: CMFormatDescription) throws {
            func parameter(_ index: Int) throws -> Bits {
                var ptr: UnsafePointer<UInt8>?, size = 0, width: Int32 = 0
                guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: index,
                    parameterSetPointerOut: &ptr, parameterSetSizeOut: &size, parameterSetCountOut: nil,
                    nalUnitHeaderLengthOut: &width) == noErr, let ptr, width == 4 else { throw Unsupported() }
                return Bits(Array(UnsafeBufferPointer(start: ptr, count: size)))
            }
            var s = try parameter(0), p = try parameter(1)
            let profile = try s.read(8)
            guard profile == 66 || profile == 77 else { throw Unsupported() }
            _ = try s.read(16)
            guard try s.ue() == 0 else { throw Unsupported() }
            frameBits = try 4 + s.ue()
            guard try s.ue() == 0 else { throw Unsupported() }
            orderBits = try 4 + s.ue()
            guard frameBits <= 16, orderBits <= 16, try s.ue() == 1 else { throw Unsupported() }
            _ = try s.read()
            let cols = try s.ue() + 1, rows = try s.ue() + 1
            guard try s.read() == 1, cols <= 256, rows <= 256 else { throw Unsupported() }
            blocks = cols * rows
            guard try p.ue() == 0, try p.ue() == 0, try p.read(2) == 0, try p.ue() == 0,
                  try p.ue() == 0, try p.ue() == 0, try p.read() == 0 else { throw Unsupported() }
            _ = try p.read(2)
            for _ in 0..<3 { _ = try p.ue() }
            deblocking = try p.read() == 1
            _ = try p.read()
            guard try p.read() == 0 else { throw Unsupported() }
        }

        func picture(_ data: CMBlockBuffer) throws -> (key: Bool, frame: Int, order: Int) {
            var at = 0
            let length = CMBlockBufferGetDataLength(data)
            while at + 5 <= length {
                var prefix = [UInt8](repeating: 0, count: min(64, length - at))
                let count = prefix.count
                guard CMBlockBufferCopyDataBytes(data, atOffset: at, dataLength: count, destination: &prefix) == noErr
                else { throw Unsupported() }
                let n = prefix.prefix(4).reduce(0) { $0 << 8 | Int($1) }
                guard n > 0, n <= length - at - 4 else { throw Unsupported() }
                let kind = prefix[4] & 31
                if kind == 5 || kind == 1 {
                    guard prefix[4] & 0x60 != 0 else { throw Unsupported() }
                    var bits = Bits(Array(prefix[4..<min(4 + n, count)]))
                    guard try bits.ue() == 0 else { throw Unsupported() }
                    _ = try bits.ue()
                    guard try bits.ue() == 0 else { throw Unsupported() }
                    let frame = try bits.read(frameBits)
                    if kind == 5 { _ = try bits.ue() }
                    return (kind == 5, frame, try bits.read(orderBits))
                }
                at += 4 + n
            }
            throw Unsupported()
        }

        func renumber(_ data: CMBlockBuffer, frame: Int, order: Int, pts: CMTime,
                      format: CMFormatDescription) throws -> CMSampleBuffer {
            let count = CMBlockBufferGetDataLength(data)
            var bytes = [UInt8](repeating: 0, count: count)
            guard count >= 9, frameBits == 5, orderBits == 6,
                  CMBlockBufferCopyDataBytes(data, atOffset: 0, dataLength: count, destination: &bytes) == noErr,
                  bytes.prefix(4).reduce(0, { $0 << 8 | Int($1) }) == count - 4,
                  bytes[4] & 31 == 1, bytes[5] & 0xe0 == 0xe0, bytes[6] & 3 == 0, bytes[7] & 128 == 0
            else { throw Unsupported() }
            // One progressive CAVLC P slice, no reference reordering. The
            // fixed-width fields end before the entropy-coded macroblocks.
            bytes[5] = 0xe0 | UInt8(frame)
            bytes[6] = UInt8(order << 2)
            if (bytes[7] == 0 && bytes[8] <= 3) { throw Unsupported() }
            return try FilmHoldEncoder.packet(bytes, pts: pts, format: format)
        }

        func skip(frame: Int, order: Int, pts: CMTime, format: CMFormatDescription) throws -> CMSampleBuffer {
            var bits = Bits()
            bits.putUE(0); bits.putUE(0); bits.putUE(0) // first MB, P slice, PPS
            bits.put(frame, frameBits)
            bits.put(order, orderBits)
            bits.put(0, 3) // default list, no reordering, sliding window
            bits.putUE(0) // slice_qp_delta
            if deblocking { bits.putUE(1) }
            bits.putUE(blocks)
            bits.put(1)
            var nal: [UInt8] = [0, 0, 0, 0, 0x21]
            for byte in bits.bytes {
                if byte <= 3 && nal.suffix(2).elementsEqual([0, 0]) { nal.append(3) }
                nal.append(byte)
            }
            nal[3] = UInt8(nal.count - 4)
            return try FilmHoldEncoder.packet(nal, pts: pts, format: format)
        }
    }

    private static func packet(_ nal: [UInt8], pts: CMTime, format: CMFormatDescription) throws -> CMSampleBuffer {
        var size = nal.count, block: CMBlockBuffer?, sample: CMSampleBuffer?
        var timing = CMSampleTimingInfo(duration: FilmHoldEncoder.duration, presentationTimeStamp: pts,
                                        decodeTimeStamp: .invalid)
        guard CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil,
                blockLength: size, blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: size,
                flags: 0, blockBufferOut: &block) == noErr, let block,
              CMBlockBufferReplaceDataBytes(with: nal, blockBuffer: block, offsetIntoDestination: 0,
                                          dataLength: size) == noErr,
              CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format,
                sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1,
                sampleSizeArray: &size, sampleBufferOut: &sample) == noErr, let sample else { throw Unsupported() }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) {
            let dictionary = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dictionary, Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return sample
    }
}
