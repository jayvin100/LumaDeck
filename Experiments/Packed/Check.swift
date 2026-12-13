#if PACKED_CHECK
import Foundation
import Metal

/// This is the only path with an output readback. Exercise edge replication,
/// a partially filled threadgroup in both dimensions, and all sixteen phases.
@main
enum PackedCheck {
    enum Failure: Error { case unavailable, malformed, failed, mismatch }

    static func main() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue()
        else { throw Failure.unavailable }
        let packed = try Packed(device: device)
        let width = 34, height = 26
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r16Float, width: width, height: height, mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = .shaderRead
        guard let input = device.makeTexture(descriptor: descriptor) else { throw Failure.unavailable }

        func read(_ name: String, count: Int) throws -> [Float16] {
            let data = try Data(contentsOf: URL(fileURLWithPath: ".build/packed/check." + name))
            guard data.count == count * 2 else { throw Failure.malformed }
            return data.withUnsafeBytes { Array($0.bindMemory(to: Float16.self)) }
        }
        for flat in [false, true] {
            let count = width * height
            let samples = flat ? [Float16](repeating: 0.75, count: count) : try read("y", count: count)
            let target = flat ? [Float16](repeating: 0.75, count: 4 * count) : try read("x2", count: 4 * count)
            input.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                          withBytes: samples, bytesPerRow: width * 2)
            guard let command = queue.makeCommandBuffer() else { throw Failure.unavailable }
            let result = try packed.encode(input, into: command)
            let stride = 256
            guard result.width == 2 * width, result.height == 2 * height,
                  let buffer = device.makeBuffer(length: stride * result.height, options: .storageModeShared),
                  let blit = command.makeBlitCommandEncoder() else { throw Failure.unavailable }
            blit.copy(from: result, sourceSlice: 0, sourceLevel: 0, sourceOrigin: .init(),
                      sourceSize: MTLSize(width: result.width, height: result.height, depth: 1),
                      to: buffer, destinationOffset: 0, destinationBytesPerRow: stride,
                      destinationBytesPerImage: stride * result.height)
            blit.endEncoding()
            command.commit()
            command.waitUntilCompleted()
            guard command.status == .completed else { throw command.error ?? Failure.failed }

            var sums = [Double](repeating: 0, count: 16)
            var peak = 0.0
            for y in 0..<result.height {
                let row = buffer.contents().advanced(by: stride * y).assumingMemoryBound(to: Float16.self)
                for x in 0..<result.width {
                    let error = abs(Double(row[x]) - Double(target[y * result.width + x]))
                    guard error.isFinite else { throw Failure.mismatch }
                    sums[4 * (y % 4) + x % 4] += error * error
                    peak = max(peak, error)
                }
            }
            let worstPhase = sqrt(sums.max()! / Double(target.count / 16))
            print("Packed flat=\(flat) worstPhaseRMSE=\(worstPhase) max=\(peak)")
            guard flat ? peak == 0 : (worstPhase < 0.003 && peak < 0.015)
            else { throw Failure.mismatch }
        }
    }
}
#endif
