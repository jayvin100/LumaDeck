import CoreMedia
import CoreVideo
import Metal
import XCTest
@testable import LumaDeck

final class RenderTests: XCTestCase {
    private func fixture(_ format: OSType = kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange) throws -> VideoFrame {
        let attributes: [CFString: Any] = [kCVPixelBufferMetalCompatibilityKey: true,
                                           kCVPixelBufferIOSurfacePropertiesKey: [:]]
        var image: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(nil, 16, 8, format, attributes as CFDictionary, &image), kCVReturnSuccess)
        return VideoFrame(buffer: try XCTUnwrap(image), sequence: 0, arrival: 1, generation: 1)
    }

    func testMailboxRejectsOldAndDuplicateFramesAcrossResets() throws {
        let image = try fixture().buffer
        var box = RenderMailbox()
        func frame(_ sequence: UInt64, _ generation: UInt64 = 0) -> VideoFrame {
            VideoFrame(buffer: image, sequence: sequence, arrival: 0, generation: generation)
        }
        XCTAssertTrue(box.offer(frame(0)))
        XCTAssertTrue(box.offer(frame(2)))
        XCTAssertFalse(box.offer(frame(1)))
        XCTAssertEqual(box.take()?.sequence, 2)
        XCTAssertNil(box.take())
        XCTAssertFalse(box.offer(frame(2)))
        XCTAssertTrue(box.offer(frame(3)))
        XCTAssertEqual(box.reset(generation: 1)?.sequence, 3)
        XCTAssertNil(box.take())
        XCTAssertFalse(box.offer(frame(4)))
        XCTAssertTrue(box.offer(frame(0, 1)))
    }

    func testDrawableHandoffRequiresAnUnchangedPendingFrame() throws {
        let image = try fixture().buffer
        var box = RenderMailbox()
        func frame(_ sequence: UInt64, _ generation: UInt64 = 0) -> VideoFrame {
            VideoFrame(buffer: image, sequence: sequence, arrival: 0, generation: generation)
        }
        let waiting = frame(1)
        XCTAssertTrue(box.offer(waiting))
        XCTAssertTrue(box.offer(frame(2)))
        XCTAssertNil(box.takeIfCurrent(waiting))
        XCTAssertEqual(box.takeIfCurrent(frame(2))?.sequence, 2)
        XCTAssertNil(box.takeIfCurrent(frame(2)))
        XCTAssertFalse(box.offer(frame(2)))
        box.reset(generation: 1)
        XCTAssertTrue(box.offer(frame(1, 1)))
        XCTAssertNil(box.takeIfCurrent(waiting))
        XCTAssertEqual(box.take()?.generation, 1)
    }

    func testAspectFitLetterboxAndPillarbox() {
        let display = VideoCompositor.viewport(width: 3840, height: 2160, targetWidth: 3024, targetHeight: 1964)
        XCTAssertEqual(display.width, 3024)
        XCTAssertEqual(display.height, 1701)
        XCTAssertEqual(display.originY, 131)
        let wide = VideoCompositor.viewport(width: 1920, height: 1080, targetWidth: 2000, targetHeight: 720)
        XCTAssertEqual(wide.width, 1280)
        XCTAssertEqual(wide.height, 720)
        XCTAssertEqual(wide.originX, 360)
    }

    func testRangeAndNeutralChroma() throws {
        let formats: [(OSType, Float, Float, Float, Float)] = [
            (kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, 64, 940, 512, 65535 / 64.0),
            (kCVPixelFormatType_420YpCbCr10BiPlanarFullRange, 0, 1023, 512, 65535 / 64.0),
            (kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, 16, 235, 128, 255),
            (kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, 0, 255, 128, 255)
        ]
        for (format, black, white, center, scale) in formats {
            let color = try VideoColor(fixture(format))
            XCTAssertFalse(color.output.hdr)
            let u = color.uniforms.range
            XCTAssertEqual(black / scale * u.x + u.y, 0, accuracy: 0.000001)
            XCTAssertEqual(white / scale * u.x + u.y, 1, accuracy: 0.000001)
            XCTAssertEqual(center / scale * u.z + u.w, 0, accuracy: 0.000001)
        }
    }

    func testFormatFallbackAndPerFrameOverride() throws {
        var frame = try fixture()
        let info = Data([3, 232, 1, 144])
        let tags: [CFString: Any] = [
            kCVImageBufferTransferFunctionKey: kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ,
            kCVImageBufferChromaLocationTopFieldKey: kCVImageBufferChromaLocation_TopLeft,
            kCVImageBufferMasteringDisplayColorVolumeKey: Data(count: 23),
            kCVImageBufferContentLightLevelInfoKey: info
        ]
        XCTAssertEqual(CMVideoFormatDescriptionCreate(allocator: nil, codecType: kCMVideoCodecType_HEVC,
            width: 16, height: 8, extensions: tags as CFDictionary, formatDescriptionOut: &frame.format), noErr)
        let hdr = try VideoColor(frame)
        XCTAssertTrue(hdr.output.hdr)
        XCTAssertEqual(hdr.output.primaries, CGColorSpace.extendedLinearITUR_2020 as String)
        XCTAssertEqual(hdr.output.contentInfo, info)
        XCTAssertNil(hdr.output.displayInfo)
        XCTAssertEqual(hdr.uniforms.sampling.x, 0.5 / 16)
        XCTAssertEqual(hdr.uniforms.sampling.y, 0.5 / 8)
        XCTAssertEqual(hdr.uniforms.matrix.x, 1.4746, accuracy: 0.00001)
        CVBufferSetAttachment(frame.buffer, kCVImageBufferTransferFunctionKey,
                              kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        let sdr = try VideoColor(frame)
        XCTAssertFalse(sdr.output.hdr)
        XCTAssertNil(sdr.output.contentInfo)
        XCTAssertEqual(sdr.uniforms.matrix.x, 1.5748, accuracy: 0.00001)
        CVBufferSetAttachment(frame.buffer, kCVImageBufferTransferFunctionKey,
                              kCVImageBufferTransferFunction_ITU_R_2100_HLG, .shouldPropagate)
        XCTAssertThrowsError(try VideoColor(frame))
    }

    /// Gray PQ patches at 0, ~100, ~1000 and 10000 nits, composited into a 16×16 target.
    private func compositePatches(tone: SIMD4<Float>) throws -> (Int, Int, Int) -> Float {
        let frame = try fixture()
        let image = frame.buffer
        CVBufferSetAttachment(image, kCVImageBufferTransferFunctionKey,
                              kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ, .shouldPropagate)
        XCTAssertEqual(CVPixelBufferLockBaseAddress(image, []), kCVReturnSuccess)
        do {
            defer { CVPixelBufferUnlockBaseAddress(image, []) }
            for plane in 0...1 {
                let base = try XCTUnwrap(CVPixelBufferGetBaseAddressOfPlane(image, plane))
                for y in 0..<CVPixelBufferGetHeightOfPlane(image, plane) {
                    let address = base.advanced(by: y * CVPixelBufferGetBytesPerRowOfPlane(image, plane))
                    let samples = address.assumingMemoryBound(to: UInt16.self)
                    // 0, ~100, ~1000, 10000 nits at video-range PQ codes.
                    let codes: [UInt16] = [64, 509, 723, 940]
                    for x in 0..<16 {
                        samples[x] = (plane == 0 ? codes[x / 4] : 512) << 6
                    }
                    if plane == 1, y == 3 {
                        samples[4] = 576 << 6
                        samples[5] = 448 << 6
                    }
                }
            }
        }
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let command = try XCTUnwrap(device.makeCommandQueue()?.makeCommandBuffer())
        let compositor = try VideoCompositor(device: device)
        let color = try VideoColor(frame)
        var cache: CVMetalTextureCache?
        XCTAssertEqual(CVMetalTextureCacheCreate(nil, nil, device, nil, &cache), kCVReturnSuccess)
        let planes = try VideoPlanes(image, color: color, cache: XCTUnwrap(cache))
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: 16,
                                                            height: 16, mipmapped: false)
        desc.storageMode = .shared
        desc.usage = [.renderTarget]
        let target = try XCTUnwrap(device.makeTexture(descriptor: desc))
        var uniforms = color.uniforms
        uniforms.tone = tone
        try compositor.encode(luma: planes.luma, chroma: planes.chroma, uniforms: uniforms,
                              into: target, command: command)
        withExtendedLifetime(planes) {
            command.commit()
            command.waitUntilCompleted()
        }
        XCTAssertEqual(command.status, .completed)
        var rgb = Array(repeating: Float16.zero, count: 16 * 16 * 4)
        target.getBytes(&rgb, bytesPerRow: 16 * 8, from: MTLRegionMake2D(0, 0, 16, 16), mipmapLevel: 0)
        return { x, y, c in Float(rgb[(y * 16 + x) * 4 + c]) }
    }

    func testP010MetalCompositorPreservesPQHighlightsAndBlackBars() throws {
        let component = try compositePatches(tone: SIMD4(repeating: 0))
        // Left-sited U/V impulse on the last row. The adjacent odd pixel
        // gets half of the chroma difference before the nonlinear EOTF.
        let even: [Float] = [0.33408, 1.33106, 3.63657]
        let odd: [Float] = [0.58510, 1.15397, 1.92572]
        for channel in 0..<3 {
            XCTAssertEqual(component(4, 11, channel), even[channel], accuracy: 0.01)
            XCTAssertEqual(component(5, 11, channel), odd[channel], accuracy: 0.01)
            XCTAssertEqual(component(14, 3, channel), 0)
            XCTAssertEqual(component(14, 12, channel), 0)
            XCTAssertEqual(component(1, 6, channel), 0, accuracy: 0.0001)
            XCTAssertEqual(component(5, 6, channel), 1, accuracy: 0.01)
            XCTAssertEqual(component(9, 6, channel), 10, accuracy: 0.1)
            XCTAssertEqual(component(14, 6, channel), 100, accuracy: 0.25)
        }
    }
    func testTonePeakAndSwitch() {
        func output(_ light: Data?, _ mastering: Data?) -> ColorOutput {
            ColorOutput(primaries: CGColorSpace.extendedLinearITUR_2020 as String, hdr: true,
                        displayInfo: mastering, contentInfo: light)
        }
        var mastering = Data(count: 24)
        mastering.replaceSubrange(16..<20, with: [0x02, 0x62, 0x5a, 0x00]) // 4000 cd/m² in 0.0001 units
        XCTAssertEqual(output(Data([3, 232, 1, 144]), mastering).peak, 10)
        XCTAssertEqual(output(nil, mastering).peak, 40)
        XCTAssertEqual(output(Data([0, 0, 0, 0]), nil).peak, 10)
        XCTAssertEqual(output(nil, Data(count: 24)).peak, 10)
        XCTAssertNil(output(nil, Data(count: 24)).declaredPeak)
        XCTAssertEqual(output(nil, mastering).declaredPeak, 4000)
        // Off when the display reaches the content peak or the headroom is unknown.
        XCTAssertEqual(ToneMap.uniform(peak: 10, headroom: 16), SIMD4(repeating: 0))
        XCTAssertEqual(ToneMap.uniform(peak: 10, headroom: 10), SIMD4(repeating: 0))
        XCTAssertEqual(ToneMap.uniform(peak: 10, headroom: 0), SIMD4(repeating: 0))
        let tone = ToneMap.uniform(peak: 10, headroom: 5.3)
        XCTAssertEqual(tone.x, 0.7518, accuracy: 0.0001) // PQ code of 1000 cd/m²
        XCTAssertEqual(tone.y, 1.5 * tone.z - 0.5, accuracy: 0.000001)
        XCTAssertEqual(ToneMap.code(1), 0.5081, accuracy: 0.0001)
        XCTAssertEqual(ToneMap.code(100), 1, accuracy: 0.00001)
    }

    func testMetalRollOffMatchesBT2390() throws {
        func linear(_ code: Float) -> Float {
            let p = pow(code, 32.0 / 2523)
            return 100 * pow(max(p - 3424.0 / 4096, 0) / (2413.0 / 128 - 2392.0 / 128 * p), 16384.0 / 2610)
        }
        func expected(_ edr: Float, _ tone: SIMD4<Float>) -> Float {
            let e = min(ToneMap.code(edr) / tone.x, 1)
            guard e > tone.y else { return edr }
            let t = (e - tone.y) / (1 - tone.y), t2 = t * t, t3 = t2 * t
            let mapped = (2 * t3 - 3 * t2 + 1) * tone.y + (t3 - 2 * t2 + t) * (1 - tone.y) + (3 * t2 - 2 * t3) * tone.z
            return linear(mapped * tone.x)
        }
        // The patches as coded: video-range luma 509, 723 and 940.
        let patches: [(x: Int, edr: Float)] = [(5, linear(445.0 / 876)), (9, linear(659.0 / 876)), (14, 100)]
        let plain = try compositePatches(tone: SIMD4(repeating: 0))

        // A 1000 cd/m² stream on a display with 5.3 of headroom. Diffuse white
        // is below the knee, the peak lands on the headroom, and nothing exceeds it.
        var tone = ToneMap.uniform(peak: 10, headroom: 5.3)
        var mapped = try compositePatches(tone: tone)
        for channel in 0..<3 {
            XCTAssertEqual(mapped(1, 6, channel), 0, accuracy: 0.0001)
            XCTAssertEqual(mapped(5, 6, channel), plain(5, 6, channel))
            XCTAssertEqual(mapped(9, 6, channel), expected(patches[1].edr, tone), accuracy: 0.03)
            XCTAssertEqual(mapped(14, 6, channel), 5.3, accuracy: 0.03)
            XCTAssertEqual(mapped(14, 3, channel), 0)
        }
        // Luma 723 codes just above 1000 cd/m², so it lands on the headroom too.
        XCTAssertEqual(expected(patches[1].edr, tone), 5.3, accuracy: 0.001)

        // A 10000 cd/m² stream on 4.0 of headroom puts all three patches on the curve.
        tone = ToneMap.uniform(peak: 100, headroom: 4)
        mapped = try compositePatches(tone: tone)
        var last: Float = 0
        for patch in patches {
            let want = expected(patch.edr, tone)
            XCTAssertLessThan(want, patch.edr)
            XCTAssertLessThanOrEqual(want, 4.001)
            XCTAssertGreaterThan(want, last)
            last = want
            for channel in 0..<3 {
                XCTAssertEqual(mapped(patch.x, 6, channel), want, accuracy: max(0.01, want * 0.01))
            }
        }
        XCTAssertEqual(last, 4, accuracy: 0.01)

        // The chroma impulse row keeps its hue: every channel scales by one factor.
        let before = (0..<3).map { plain(4, 11, $0) }, after = (0..<3).map { mapped(4, 11, $0) }
        let factor = after[2] / before[2]
        XCTAssertLessThan(factor, 1)
        for channel in 0..<3 { XCTAssertEqual(after[channel], before[channel] * factor, accuracy: 0.01) }
    }
}
