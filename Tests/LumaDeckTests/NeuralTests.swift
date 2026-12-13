import Metal
import XCTest
@testable import LumaDeck

final class NeuralTests: XCTestCase {
    func testInvalidModelAndInputAreRejected() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        XCTAssertThrowsError(try NeuralScaler(device: device, channels: 12))
        let scaler = try NeuralScaler(device: device, channels: 8)
        let command = try XCTUnwrap(device.makeCommandQueue()?.makeCommandBuffer())
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rg16Unorm, width: 16, height: 16, mipmapped: false)
        let chroma = try XCTUnwrap(device.makeTexture(descriptor: descriptor))
        XCTAssertThrowsError(try scaler.encode(chroma, into: command))
    }

    func testBothModelsHandleOddSizesAndReuseScratchAcrossCommands() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let queue = try XCTUnwrap(device.makeCommandQueue())
        for channels in [8, 16] {
            let scaler = try NeuralScaler(device: device, channels: channels)
            var previous: MTLTexture?
            for width in [19, 19, 17] {
                let input = MTLTextureDescriptor.texture2DDescriptor(
                    pixelFormat: .r16Unorm, width: width, height: 13, mipmapped: false)
                input.storageMode = .shared
                input.usage = .shaderRead
                let source = try XCTUnwrap(device.makeTexture(descriptor: input))
                var values = [UInt16]()
                for y in 0..<13 {
                    for x in 0..<width {
                        let code = 64 + (53*x + 13*y + 7*x*y) % 877
                        values.append(UInt16(code << 6))
                    }
                }
                source.replace(region: MTLRegionMake2D(0, 0, width, 13), mipmapLevel: 0,
                               withBytes: values, bytesPerRow: width * 2)
                let command = try XCTUnwrap(queue.makeCommandBuffer())
                let result = try scaler.encode(source, into: command)
                XCTAssertEqual(result.width, width * 2)
                XCTAssertEqual(result.height, 26)
                XCTAssertEqual(result.pixelFormat, .r16Float)
                if let previous { XCTAssertEqual(previous === result, width == 19) }
                previous = result

                let buffer = try XCTUnwrap(device.makeBuffer(length: 512, options: .storageModeShared))
                let blit = try XCTUnwrap(command.makeBlitCommandEncoder())
                blit.copy(from: result, sourceSlice: 0, sourceLevel: 0, sourceOrigin: .init(),
                          sourceSize: .init(width: 2, height: 2, depth: 1), to: buffer,
                          destinationOffset: 0, destinationBytesPerRow: 256, destinationBytesPerImage: 512)
                blit.endEncoding()
                command.commit()
                command.waitUntilCompleted()
                XCTAssertEqual(command.status, .completed, "\(String(describing: command.error))")

                // Upper-left 2×2 from the independent CPU evaluator. The 7-pixel
                // source neighborhood is identical at both widths.
                let expected: [Float] = channels == 8
                    ? [0.054596, 0.068604, 0.057953, 0.072449]
                    : [0.054810, 0.068604, 0.057800, 0.072083]
                let half = buffer.contents().assumingMemoryBound(to: Float16.self)
                for index in 0..<4 {
                    let actual = Float(half[(index / 2) * 128 + index % 2])
                    XCTAssertEqual(actual, expected[index], accuracy: 0.005)
                }
            }
        }
    }
}
