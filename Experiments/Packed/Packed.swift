import Foundation
import Metal

/// Lab only. Serialize encodes on one queue and consume the returned texture
/// before the next encode reuses it.
final class Packed {
    private enum Failure: Error {
        case invalidWeights, missingKernel, invalidSource, allocation, encoder
    }

    private struct Scratch {
        let skip, ping, pong, output: MTLTexture

        init(_ source: MTLTexture) throws {
            let features = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba16Float, width: source.width / 2, height: source.height / 2,
                mipmapped: false)
            features.textureType = .type2DArray
            features.arrayLength = 4
            features.usage = [.shaderRead, .shaderWrite]
            features.storageMode = .private
            let result = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .r16Float, width: source.width * 2, height: source.height * 2,
                mipmapped: false)
            result.usage = [.shaderRead, .shaderWrite]
            result.storageMode = .private
            guard let skip = source.device.makeTexture(descriptor: features),
                  let ping = source.device.makeTexture(descriptor: features),
                  let pong = source.device.makeTexture(descriptor: features),
                  let output = source.device.makeTexture(descriptor: result)
            else { throw Failure.allocation }
            self.skip = skip
            self.ping = ping
            self.pong = pong
            self.output = output
        }
    }

    private let weights: MTLBuffer
    private let extract, map, project: MTLComputePipelineState
    private var scratch: Scratch?

    init(device: MTLDevice) throws {
        let data = try Data(contentsOf: URL(fileURLWithPath: ".build/packed/weights.f16"))
        guard data.count == 9840 * 2, let buffer = data.withUnsafeBytes({ bytes in
            device.makeBuffer(bytes: bytes.baseAddress!, length: data.count, options: .storageModeShared)
        }) else { throw Failure.invalidWeights }
        weights = buffer
        let code = try String(contentsOfFile: "Experiments/Packed/Packed.metal", encoding: .utf8)
        let library = try device.makeLibrary(source: code, options: nil)
        func pipeline(_ name: String) throws -> MTLComputePipelineState {
            guard let kernel = library.makeFunction(name: name) else { throw Failure.missingKernel }
            return try device.makeComputePipelineState(function: kernel)
        }
        extract = try pipeline("packedExtract")
        map = try pipeline("packedMap")
        project = try pipeline("packedProject")
    }

    func encode(_ source: MTLTexture, into command: MTLCommandBuffer) throws -> MTLTexture {
        guard source.textureType == .type2D, source.width <= 8192, source.height <= 8192,
              source.width.isMultiple(of: 2), source.height.isMultiple(of: 2),
              source.device.registryID == weights.device.registryID,
              command.device.registryID == weights.device.registryID,
              [.r8Unorm, .r16Unorm, .r16Float].contains(source.pixelFormat)
        else { throw Failure.invalidSource }

        let work: Scratch
        if let cached = scratch, cached.output.width == 2 * source.width,
           cached.output.height == 2 * source.height {
            work = cached
        } else {
            work = try Scratch(source)
            scratch = work
        }
        guard let encoder = command.makeComputeCommandEncoder(dispatchType: .serial)
        else { throw Failure.encoder }
        encoder.label = "Packed x2"
        encoder.setBuffer(weights, offset: 0, index: 0)
        let grid = MTLSize(width: source.width / 2, height: source.height / 2, depth: 1)
        let group = MTLSize(width: 16, height: 8, depth: 1)
        func dispatch(_ state: MTLComputePipelineState, _ input: MTLTexture, _ output: MTLTexture) {
            encoder.setComputePipelineState(state)
            encoder.setTexture(input, index: 0)
            encoder.setTexture(output, index: 1)
            encoder.dispatchThreads(grid, threadsPerThreadgroup: group)
        }
        dispatch(extract, source, work.skip)
        encoder.setTexture(work.skip, index: 2)
        func mapping(_ index: UInt32, _ input: MTLTexture, _ output: MTLTexture) {
            var layer = index
            encoder.setBytes(&layer, length: MemoryLayout<UInt32>.size, index: 1)
            dispatch(map, input, output)
        }
        mapping(0, work.skip, work.ping)
        mapping(1, work.ping, work.pong)
        mapping(2, work.pong, work.ping)
        encoder.setTexture(source, index: 2)
        dispatch(project, work.ping, work.output)
        encoder.endEncoding()
        return work.output
    }
}
