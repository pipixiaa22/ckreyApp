import CoreVideo
import Foundation
import Metal

extension Checks {
    // Compare pre-encode video-range planes to independently drawn Quartz
    // frames. Include partial threadgroups and padded input/output rows.
    static func filmMetalFrames(_ book: Publication, store: AssetStore) async throws {
        guard MTLCreateSystemDefaultDevice() != nil else {
            print("Metal unavailable · testing Quartz export only")
            return
        }
        guard let metal = FilmMetal() else { throw StudioError("无法创建 Metal 合成管线") }
        for transition in [FilmTransition.dissolve, .black, .cut] {
            var draft = book.film!
            draft.scenes[0].transition = transition
            let plan = try FilmPlan(book: book, draft: draft, store: store, edge: 336)
            let cpu = FilmFrames(plan: plan, store: store, preview: false, space: FilmFrames.videoSpace)
            let gpu = FilmFrames(plan: plan, store: store, preview: false, space: FilmFrames.videoSpace)
            let attrs: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                kCVPixelBufferWidthKey as String: Int(plan.size.width),
                kCVPixelBufferHeightKey as String: Int(plan.size.height),
                kCVPixelBufferMetalCompatibilityKey as String: true,
                kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            ]
            var raw: CVPixelBufferPool?
            guard CVPixelBufferPoolCreate(nil, nil, attrs as CFDictionary, &raw) == kCVReturnSuccess, let pool = raw
            else { throw StudioError("无法创建 Metal 测试缓冲池") }
            let shot = plan.shots[0]
            let first = shot.lines[0]
            var buffer: CVPixelBuffer?
            let times = [0, FilmClock.frame, first.box, first.start, first.start + FilmClock.frame,
                         shot.end - 1, shot.end, shot.end + shot.transitionDuration / 3,
                         shot.end + shot.transitionDuration / 2, shot.next - 1, shot.next, plan.duration - 1, 0]
            for time in times {
                let bitmap = try await cpu.image(at: time)
                let fresh = try await gpu.pixelBuffer(at: time, metal: metal, pool: pool)
                if time == FilmClock.frame { try check(fresh == nil, "静止段重复渲染") }
                buffer = fresh ?? buffer
                guard let buffer else { throw StudioError("Metal 缺少首帧") }
                try comparePlanes(buffer, bitmap, "\(transition) @ \(time)")
            }
        }
        print("✓ Metal NV12 · Rec.709 luma/chroma, static reuse, text, dissolve, black, cut, reverse seek")
    }

    private static func comparePlanes(_ frame: CVPixelBuffer, _ image: CGImage, _ label: String) throws {
        guard let data = image.dataProvider?.data, let bgra = CFDataGetBytePtr(data),
            CVPixelBufferLockBaseAddress(frame, .readOnly) == kCVReturnSuccess
        else { throw StudioError("无法读取参考画面") }
        defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
        let y = CVPixelBufferGetBaseAddressOfPlane(frame, 0)!.assumingMemoryBound(to: UInt8.self)
        let uv = CVPixelBufferGetBaseAddressOfPlane(frame, 1)!.assumingMemoryBound(to: UInt8.self)
        let strideY = CVPixelBufferGetBytesPerRowOfPlane(frame, 0)
        let strideUV = CVPixelBufferGetBytesPerRowOfPlane(frame, 1)
        var worst = 0.0
        for row in stride(from: 0, to: image.height, by: 2) {
            for col in stride(from: 0, to: image.width, by: 2) {
                var u = 128.0, v = 128.0
                for i in 0..<4 {
                    let x = col + i % 2, h = row + i / 2
                    let src = bgra + h * image.bytesPerRow + x * 4
                    let b = Double(src[0]), g = Double(src[1]), r = Double(src[2])
                    let l = r * 0.2126 + g * 0.7152 + b * 0.0722
                    worst = max(worst, abs(Double(y[h * strideY + x]) - (16 + l * 219 / 255)))
                    u += 28 * (b - l) / (255 * (1 - 0.0722))
                    v += 28 * (r - l) / (255 * (1 - 0.2126))
                }
                let offset = row / 2 * strideUV + col
                worst = max(worst, abs(Double(uv[offset]) - u), abs(Double(uv[offset + 1]) - v))
            }
        }
        // Quartz rounds intermediate alpha to 8 bits. Metal rounds once after blending.
        try check(worst <= 2.5, "Metal \(label) Y/Cb/Cr 最大偏差 \(worst)")
    }
}
