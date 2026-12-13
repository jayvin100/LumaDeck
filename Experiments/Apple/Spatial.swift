import Foundation
import Metal
import MetalFX

// Linear extended-range patches. The lower half contains a ramp and fine bars
// to discourage optimizations specific to constant inputs.
private typealias Pixel = SIMD4<Float16>
private let patches: [Pixel] = [
    [0, 0, 0, 1], [0.01, 0.01, 0.01, 1], [0.18, 0.18, 0.18, 1],
    [1, 1, 1, 1], [2, 2, 2, 1], [4, 4, 4, 1], [2, 1, 0.5, 1], [0.25, 0.5, 1, 1]
]

private func fill(_ texture: MTLTexture) {
    let (w, h) = (texture.width, texture.height)
    var pixels = [Pixel](repeating: .zero, count: w * h)
    for y in 0..<h {
        for x in 0..<w {
            if y < h / 2 {
                pixels[y * w + x] = patches[x * patches.count / w]
            } else {
                let ramp = Float16(4 * Float(x) / Float(w - 1))
                let bars: Float16 = ((x + y) / 3).isMultiple(of: 2) ? 1 : 0
                pixels[y * w + x] = [ramp, bars, ramp * bars, 1]
            }
        }
    }
    pixels.withUnsafeBytes {
        texture.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0,
                        withBytes: $0.baseAddress!, bytesPerRow: w * MemoryLayout<Pixel>.stride)
    }
}

private func validate(_ buffer: MTLBuffer, width: Int, height: Int, stride: Int) throws {
    var errors = [Float](repeating: 0, count: patches.count)
    for y in 0..<height {
        let row = buffer.contents().advanced(by: y * stride).assumingMemoryBound(to: Pixel.self)
        for x in 0..<width {
            let index = x * patches.count / width
            let left = index * width / patches.count
            let right = (index + 1) * width / patches.count
            for c in 0..<3 {
                let value = Float(row[x][c])
                try check(value.isFinite, "Nonfinite MetalFX RGB component")
                if y >= 32 && y < height / 2 - 32 && x >= left + 32 && x < right - 32 {
                    errors[index] = max(errors[index], abs(value - Float(patches[index][c])))
                }
            }
        }
    }
    print("MetalFX HDR \(width)x\(height) patch-interior maximum RGB absolute errors:", errors)
    for (index, patch) in patches.enumerated() {
        let tolerance = max(0.002, 0.02 * Float(max(patch.x, patch.y, patch.z)))
        try check(errors[index] <= tolerance, "Patch \(index) exceeded \(tolerance)")
    }
}

func metalFX(benchmark: Bool) throws {
    guard let device = MTLCreateSystemDefaultDevice(),
          MTLFXSpatialScalerDescriptor.supportsDevice(device),
          let queue = device.makeCommandQueue()
    else { throw Failure("MetalFX Spatial unavailable") }
    let desc = MTLFXSpatialScalerDescriptor()
    desc.inputWidth = 1920
    desc.inputHeight = 1080
    desc.outputWidth = 3024
    desc.outputHeight = 1701
    desc.colorTextureFormat = .rgba16Float
    desc.outputTextureFormat = .rgba16Float
    desc.colorProcessingMode = .hdr
    guard let scaler = desc.makeSpatialScaler(device: device) else {
        throw Failure("HDR spatial scaler creation failed")
    }
    func texture(_ width: Int, _ height: Int, _ storage: MTLStorageMode, _ usage: MTLTextureUsage)
        throws -> MTLTexture {
        let spec = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width,
                                                            height: height, mipmapped: false)
        spec.storageMode = storage
        spec.usage = usage
        guard let texture = device.makeTexture(descriptor: spec) else { throw Failure("No texture") }
        return texture
    }
    let input = try texture(desc.inputWidth, desc.inputHeight, .shared, scaler.colorTextureUsage)
    let output = try texture(desc.outputWidth, desc.outputHeight, .private, scaler.outputTextureUsage)
    fill(input)
    scaler.colorTexture = input
    scaler.inputContentWidth = input.width
    scaler.inputContentHeight = input.height
    scaler.outputTexture = output
    let stride = (output.width * MemoryLayout<Pixel>.stride + 255) & ~255
    guard let buffer = device.makeBuffer(length: stride * output.height, options: .storageModeShared)
    else { throw Failure("No validation buffer") }

    func run(readback: Bool) throws -> MTLCommandBuffer {
        guard let cmd = queue.makeCommandBuffer() else { throw Failure("No command buffer") }
        scaler.encode(commandBuffer: cmd)
        if readback {
            guard let blit = cmd.makeBlitCommandEncoder() else { throw Failure("No blit encoder") }
            blit.copy(from: output, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
                      sourceSize: MTLSize(width: output.width, height: output.height, depth: 1),
                      to: buffer, destinationOffset: 0, destinationBytesPerRow: stride,
                      destinationBytesPerImage: buffer.length)
            blit.endEncoding()
        }
        cmd.commit()
        cmd.waitUntilCompleted()
        if let error = cmd.error { throw error }
        try check(cmd.status == .completed, "Incomplete MetalFX work")
        return cmd
    }

    _ = try run(readback: true)
    try validate(buffer, width: output.width, height: output.height, stride: stride)
    if benchmark {
        try sample("MetalFX Spatial scaler-only GPU time, RGBA16Float") {
            let command = try run(readback: false)
            return command.gpuEndTime - command.gpuStartTime
        }
    }
}
