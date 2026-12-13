import Foundation
import Metal

/// Offline only. Consume each result before the next encode on the same ordered queue.
final class Directional {
    private enum Failure: Error { case invalidWeights, missingKernel, invalidSource, allocation, encoder }

    private let pipeline: MTLComputePipelineState
    private let weights: MTLTexture
    private var output: MTLTexture?

    init(device: MTLDevice) throws {
        let path = "Experiments/Directional/Directional.metal"
        let code = try String(contentsOfFile: path, encoding: .utf8)
        let library = try device.makeLibrary(source: code, options: nil)
        guard let kernel = library.makeFunction(name: "directional") else { throw Failure.missingKernel }
        pipeline = try device.makeComputePipelineState(function: kernel)

        // One 7×7 tile per feature, one RGBA half-vector per filter node.
        let url = URL(fileURLWithPath: ".build/directional/filters.f16")
        let data = try Data(contentsOf: url)
        let width = 32 * 7, height = 7, pitch = width * 4 * MemoryLayout<Float16>.stride
        guard data.count == pitch * height else { throw Failure.invalidWeights }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
        descriptor.usage = .shaderRead
        descriptor.storageMode = .shared
        guard let atlas = device.makeTexture(descriptor: descriptor) else { throw Failure.allocation }
        try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            guard let start = bytes.baseAddress, bytes.bindMemory(to: Float16.self).allSatisfy(\.isFinite)
            else { throw Failure.invalidWeights }
            atlas.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                          withBytes: start, bytesPerRow: pitch)
        }
        weights = atlas
    }

    func encode(_ source: MTLTexture, into command: MTLCommandBuffer) throws -> MTLTexture {
        let device = pipeline.device
        guard source.textureType == .type2D, source.width <= 8192, source.height <= 8192,
              source.device.registryID == device.registryID, command.device.registryID == device.registryID,
              source.pixelFormat == .r16Unorm || source.pixelFormat == .r8Unorm || source.pixelFormat == .r16Float
        else { throw Failure.invalidSource }

        if output?.width != source.width * 2 || output?.height != source.height * 2 {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .r16Float, width: source.width * 2, height: source.height * 2, mipmapped: false)
            descriptor.storageMode = .private
            descriptor.usage = [.shaderRead, .shaderWrite]
            output = device.makeTexture(descriptor: descriptor)
        }
        guard let output else { throw Failure.allocation }
        guard let encoder = command.makeComputeCommandEncoder() else { throw Failure.encoder }
        encoder.label = "Directional luma ×2"
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(source, index: 0)
        encoder.setTexture(weights, index: 1)
        encoder.setTexture(output, index: 2)
        encoder.dispatchThreads(MTLSize(width: source.width, height: source.height, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: 16, height: 8, depth: 1))
        encoder.endEncoding()
        return output
    }
}
