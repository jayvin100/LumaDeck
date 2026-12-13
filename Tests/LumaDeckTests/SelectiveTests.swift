import Metal
import XCTest
@testable import LumaDeck

final class SelectiveTests: XCTestCase {
    #if DEBUG
    func testEveryNormalizedCodeSurvivesTheMetalHistoryBuffer() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let queue = try XCTUnwrap(device.makeCommandQueue())
        let scaler = try NeuralScaler(device: device, channels: 16, selective: true)
        for format: MTLPixelFormat in [.r16Unorm, .r8Unorm] {
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: 256,
                                                                 height: 256, mipmapped: false)
            desc.storageMode = .shared
            let texture = try XCTUnwrap(device.makeTexture(descriptor: desc))
            let region = MTLRegionMake2D(0, 0, 256, 256)
            let codes = (0..<65536).map { UInt16($0) }
            if format == .r16Unorm {
                texture.replace(region: region, mipmapLevel: 0, withBytes: codes, bytesPerRow: 512)
            } else {
                let bytes = codes.map { UInt8(truncatingIfNeeded: $0) }
                texture.replace(region: region, mipmapLevel: 0, withBytes: bytes, bytesPerRow: 256)
            }
            let command = try XCTUnwrap(queue.makeCommandBuffer())
            _ = try scaler.encode(texture, into: command)
            let history = try XCTUnwrap(scaler.previousLumaForTesting)
            let length = codes.count * MemoryLayout<UInt16>.stride
            XCTAssertEqual(history.length, length)
            let result = try XCTUnwrap(device.makeBuffer(length: length, options: .storageModeShared))
            let blit = try XCTUnwrap(command.makeBlitCommandEncoder())
            blit.copy(from: history, sourceOffset: 0, to: result, destinationOffset: 0, size: length)
            blit.endEncoding()
            command.commit()
            command.waitUntilCompleted()
            XCTAssertEqual(command.status, .completed)
            let values = result.contents().assumingMemoryBound(to: UInt16.self)
            XCTAssertTrue(codes.indices.allSatisfy { i in
                values[i] == (format == .r16Unorm ? codes[i] : (codes[i] & 255) * 257)
            })
        }
    }
    #endif

    func testExactLumaAcrossTileEdgesFramesAndDiscardedCommands() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let queue = try XCTUnwrap(device.makeCommandQueue())
        let reference = try NeuralScaler(device: device, channels: 16)
        let candidate = try NeuralScaler(device: device, channels: 16, selective: true)
        func render(_ model: NeuralScaler, _ input: MTLTexture, edit: Int = -1) throws -> Data {
            let command = try XCTUnwrap(queue.makeCommandBuffer())
            let output = try model.encode(input, into: command)
            let n = output.width * 2
            let stride = (n + 255) & ~255
            let buffer = try XCTUnwrap(device.makeBuffer(length: stride * output.height, options: .storageModeShared))
            let blit = try XCTUnwrap(command.makeBlitCommandEncoder())
            blit.copy(from: output, sourceSlice: 0, sourceLevel: 0, sourceOrigin: .init(),
                      sourceSize: MTLSize(width: output.width, height: output.height, depth: 1),
                      to: buffer, destinationOffset: 0, destinationBytesPerRow: stride,
                      destinationBytesPerImage: stride * output.height)
            #if DEBUG
            let mask = model.workMaskForTesting
            var copied: MTLBuffer?
            if let mask {
                copied = try XCTUnwrap(device.makeBuffer(length: mask.length, options: .storageModeShared))
                blit.copy(from: mask, sourceOffset: 0, to: copied!, destinationOffset: 0, size: mask.length)
            } else {
                XCTAssertEqual(edit, -1)
            }
            #endif
            blit.endEncoding()
            command.commit()
            command.waitUntilCompleted()
            XCTAssertEqual(command.status, .completed)
            #if DEBUG
            if let copied {
                let nx = (input.width + 15) / 16
                let total = nx * ((input.height + 7) / 8)
                let flags = UnsafeBufferPointer(start: copied.contents().assumingMemoryBound(to: UInt32.self), count: total)
                switch edit {
                case 0, 16, 17:
                    XCTAssertTrue(flags.allSatisfy { $0 == 3 }, "A cold or discarded command must prime all tiles")
                case 1, 15, 18:
                    XCTAssertTrue(flags.allSatisfy { $0 == 0 }, "An exact repeat should skip all neural work")
                case 6:
                    // At (95,55), only tile (5,6) changes.
                    for i in 0..<total {
                        let distance = max(abs(i % nx - 5), abs(i / nx - 6))
                        XCTAssertEqual(flags[i], distance <= 1 ? 3 : distance == 2 ? 2 : 0)
                    }
                default: break
                }
            }
            #endif
            var bytes = Data()
            for row in 0..<output.height {
                bytes.append(buffer.contents().advanced(by: row * stride).assumingMemoryBound(to: UInt8.self), count: n)
            }
            return bytes
        }

        for (width, height) in [(193, 113), (192, 112), (193, 113)] {
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r16Unorm,
                        width: width, height: height, mipmapped: false)
            desc.storageMode = .shared
            let input = try XCTUnwrap(device.makeTexture(descriptor: desc))
            var pixels = (0..<(width * height)).map { UInt16((($0 * 71) % 877 + 64) << 6) }
            func upload() {
                input.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                              withBytes: pixels, bytesPerRow: width * 2)
            }
            let edits = [(0,0), (width-1,height-1), (15,7), (16,8), (95,55), (96,56), (95,55),
                         (127,0), (0,103), (80,47), (80,48), (79,47), (79,48)]
            for i in 0..<36 {
                if i >= 2, i < edits.count + 2 {
                    let (x, y) = edits[i-2]
                    pixels[y * width + x] ^= 512 << 6
                } else if i == 16 {
                    candidate.invalidate()
                } else if i == 17 {
                    pixels[width * 32 + 48] ^= 64
                    upload()
                    let discarded = try XCTUnwrap(queue.makeCommandBuffer())
                    _ = try candidate.encode(input, into: discarded)
                } else if i > 18 {
                    for j in stride(from: (i * 777) % pixels.count, to: pixels.count, by: i == 28 ? 1 : 1987) {
                        pixels[j] ^= 256 << 6
                    }
                }
                upload()
                let expected = try render(reference, input)
                let actual = try render(candidate, input, edit: i)
                XCTAssertTrue(actual == expected, "Mismatch \(width)×\(height), edit \(i)")
            }
        }
    }

    func testSinglePlaybackPathHasNoPresetLabelOrAdaptiveSwitch() {
        let telemetry = Telemetry()
        telemetry.reset(generation: 1, quality: .playback)
        XCTAssertTrue(telemetry.report().contains(#""quality":"Playback""#))
        let overlay = telemetry.snapshot()
        for label in ["Spatial", "Advanced", "Adaptive", "Direct"] {
            XCTAssertFalse(overlay.contains(label))
        }
    }
}
