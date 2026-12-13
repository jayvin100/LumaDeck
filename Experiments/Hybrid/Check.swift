#if HYBRID_CHECK
import Foundation
import Metal

/// The dense copy shares the classifier and always recomputes both paths.
/// Compare final luma after every transition, including partially filled tiles.
@main
struct HybridCheck {
    enum Failure: Error { case setup, gpu, mismatch(Int), policy(Int) }
    static func main() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue()
        else { throw Failure.setup }
        let width = 233, height = 91
        let nx = (width + 15) / 16, count = nx * ((height + 7) / 8)
        let pitch = (width * 4 + 255) & ~255, bytes = pitch * (height * 2)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r16Unorm, width: width, height: height, mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = .shaderRead
        guard let src = device.makeTexture(descriptor: descriptor),
              let results = device.makeBuffer(length: bytes * 2 + count * 8, options: .storageModeShared)
        else { throw Failure.setup }
        let sparse = try Hybrid(device: device), dense = try Hybrid(device: device)
        dense.forceDense = true
        var previous = [UInt16]()
        let sequence = [0, 1, 2, 3, 3, 4, 4, 5, 6, 7, 8, 9, 10, 10]
        for (index, tick) in sequence.enumerated() {
            // Move the left field with two stable high-contrast strokes. Stop
            // after four changes, then perturb tile seams and the last pixel.
            var pixels = [UInt16](repeating: 0, count: width * height)
            for y in 0..<height {
                for x in 0..<width {
                    var code = 100 + (17*x + 37*y) % 181
                    if x < 176 && min(4, tick) % 2 == 1 { code += 520 }
                    if (40..<48).contains(y) && (84...85).contains(x) { code = x == 84 ? 64 : 900 }
                    if x == 191 && y == 63 && tick >= 5 { code += tick - 4 }
                    if x == 192 && y == 64 && tick >= 9 { code += 510 }
                    if x == width - 1 && y == height - 1 && tick == 10 { code += 480 }
                    pixels[y * width + x] = UInt16(code * 64)
                }
            }
            pixels.withUnsafeBytes {
                src.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                            withBytes: $0.baseAddress!, bytesPerRow: width * 2)
            }
            guard let command = queue.makeCommandBuffer() else { throw Failure.setup }
            let a = try sparse.encode(src, into: command)
            let b = try dense.encode(src, into: command)
            guard let blit = command.makeBlitCommandEncoder(), let mask = sparse.maskForCheck,
                  let state = sparse.stateForCheck else { throw Failure.setup }
            for (offset, texture) in [(0, a), (bytes, b)] {
                blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: .init(),
                          sourceSize: MTLSize(width: width * 2, height: height * 2, depth: 1),
                          to: results, destinationOffset: offset, destinationBytesPerRow: pitch,
                          destinationBytesPerImage: bytes)
            }
            blit.copy(from: mask, sourceOffset: 0, to: results, destinationOffset: 2 * bytes, size: count * 4)
            blit.copy(from: state, sourceOffset: 0, to: results, destinationOffset: 2 * bytes + count * 4,
                      size: count * 4)
            blit.endEncoding()
            command.commit()
            command.waitUntilCompleted()
            guard command.status == .completed else { throw Failure.gpu }
            let p = results.contents()
            var current = [UInt16]()
            for y in 0..<(height * 2) {
                let row = p.advanced(by: pitch * y)
                guard memcmp(row, row.advanced(by: bytes), width * 4) == 0 else { throw Failure.mismatch(index) }
                current += UnsafeBufferPointer(start: row.assumingMemoryBound(to: UInt16.self), count: width * 2)
            }
            let work = p.advanced(by: 2 * bytes).assumingMemoryBound(to: UInt32.self)
            let weights = work.advanced(by: count)
            let moving = nx * 3 + 2, hud = nx * 5 + 5
            let held = index > 0 && sequence[index-1] == tick
            guard weights[moving] & 7 == UInt32(min(4, abs(4 - tick))), weights[hud] & 7 == 4,
                  held || tick != 4 || work[moving] == 4,
                  !held || (current == previous && (0..<count).allSatisfy({ work[$0] == 0 }))
            else { throw Failure.policy(index) }
            previous = current
        }
        print("Hybrid matched full recomputation on \(sequence.count) frames including held fades, HUD and tile edges.")
    }
}
#endif
