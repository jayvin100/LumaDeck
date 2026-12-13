import Foundation
import Metal

/// One renderer owns this scratch space. Encode and commit in order on one
/// command queue. Sample the returned texture before the next encode overwrites
/// it. Scratch is private to the GPU and tracked across command buffers.
final class NeuralScaler {
    private enum Failure: LocalizedError {
        case invalidChannels, missingModel, missingKernel, invalidSource, allocation, encoder

        var errorDescription: String? {
            switch self {
            case .invalidChannels: return "FSRCNNX requires 8 or 16 channels."
            case .missingModel: return "The FSRCNNX shader is missing. Run Scripts/neural.sh before building."
            case .missingKernel: return "A required FSRCNNX layer is missing."
            case .invalidSource: return "FSRCNNX requires a compatible two-dimensional luma texture."
            case .allocation: return "Unable to allocate Metal textures for neural scaling."
            case .encoder: return "Unable to start a neural scaling pass."
            }
        }
    }

    private struct Scratch {
        let feature, ping, pong, result: MTLTexture

        init(device: MTLDevice, width: Int, height: Int, channels: Int) throws {
            let plane = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
            plane.textureType = .type2DArray
            plane.arrayLength = channels / 4
            plane.storageMode = .private
            plane.usage = [.shaderRead, .shaderWrite]

            let output = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .r16Float, width: width * 2, height: height * 2, mipmapped: false)
            output.storageMode = .private
            output.usage = [.shaderRead, .shaderWrite]
            guard let feature = device.makeTexture(descriptor: plane),
                  let ping = device.makeTexture(descriptor: plane),
                  let pong = device.makeTexture(descriptor: plane),
                  let result = device.makeTexture(descriptor: output) else { throw Failure.allocation }
            self.feature = feature
            self.ping = ping
            self.pong = pong
            self.result = result
        }
    }

    private let device: MTLDevice
    private let channels: Int
    private let layers: [MTLComputePipelineState]
    private var scratch: Scratch?

    init(device: MTLDevice, channels: Int) throws {
        guard channels == 8 || channels == 16 else { throw Failure.invalidChannels }
        guard let url = Bundle.module.url(forResource: "FSRCNNX-\(channels)",
                                          withExtension: "metal", subdirectory: "Neural") else {
            throw Failure.missingModel
        }
        self.device = device
        self.channels = channels
        let library = try device.makeLibrary(source: String(contentsOf: url, encoding: .utf8), options: nil)
        layers = try (0..<6).map { index in
            guard let function = library.makeFunction(name: "layer\(index)") else { throw Failure.missingKernel }
            return try device.makeComputePipelineState(function: function)
        }
    }

    /// P010 arrives MSB-aligned. R16Unorm sampling produces code * 64 / 65535.
    /// Preserve that nonlinear code domain through the model. Range conversion,
    /// chroma reconstruction and transfer decoding belong to the compositor.
    func encode(_ source: MTLTexture, into command: MTLCommandBuffer) throws -> MTLTexture {
        guard source.textureType == .type2D, source.width <= 8192, source.height <= 8192,
              source.device.registryID == device.registryID, command.device.registryID == device.registryID,
              source.pixelFormat == .r16Unorm || source.pixelFormat == .r8Unorm else {
            throw Failure.invalidSource
        }
        let work: Scratch
        if let cached = scratch, cached.feature.width == source.width, cached.feature.height == source.height {
            work = cached
        } else {
            work = try Scratch(device: device, width: source.width, height: source.height, channels: channels)
            scratch = work
        }

        guard let encoder = command.makeComputeCommandEncoder(dispatchType: .serial) else { throw Failure.encoder }
        encoder.label = "FSRCNNX \(channels)"
        let grid = MTLSize(width: source.width, height: source.height, depth: 1)
        let group = MTLSize(width: 16, height: 8, depth: 1)
        func dispatch(_ layer: Int, _ input: MTLTexture, _ output: MTLTexture) {
            encoder.setComputePipelineState(layers[layer])
            encoder.setTexture(input, index: 0)
            encoder.setTexture(output, index: 1)
            encoder.dispatchThreads(grid, threadsPerThreadgroup: group)
        }
        dispatch(0, source, work.feature)
        dispatch(1, work.feature, work.ping)
        dispatch(2, work.ping, work.pong)
        dispatch(3, work.pong, work.ping)
        encoder.setTexture(work.feature, index: 2)
        dispatch(4, work.ping, work.pong)
        dispatch(5, work.pong, work.result)
        encoder.endEncoding()
        return work.result
    }
}
