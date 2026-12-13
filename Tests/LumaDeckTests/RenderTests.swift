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

    func testP010MetalCompositorPreservesPQHighlightsAndBlackBars() throws {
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
        try compositor.encode(luma: planes.luma, chroma: planes.chroma, uniforms: color.uniforms,
                              into: target, command: command)
        withExtendedLifetime(planes) {
            command.commit()
            command.waitUntilCompleted()
        }
        XCTAssertEqual(command.status, .completed)
        var rgb = Array(repeating: Float16.zero, count: 16 * 16 * 4)
        target.getBytes(&rgb, bytesPerRow: 16 * 8, from: MTLRegionMake2D(0, 0, 16, 16), mipmapLevel: 0)
        func component(_ x: Int, _ y: Int, _ c: Int) -> Float { Float(rgb[(y * 16 + x) * 4 + c]) }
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
}
