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

    // Only the completed final luma image persists as valid output. Ping and
    // pong are scratch. Each selected output needs all its upstream work.
    private struct Masks {
        let previous, dirty, work: MTLBuffer
        let tiles: MTLSize
        let format: MTLPixelFormat
        init(_ source: MTLTexture) throws {
            let nx = (source.width + 15) / 16, ny = (source.height + 7) / 8
            let flags = nx * ny * MemoryLayout<UInt32>.stride
            let bytes = source.width * source.height * MemoryLayout<UInt16>.stride
            guard let previous = source.device.makeBuffer(length: bytes, options: .storageModePrivate),
                  let dirty = source.device.makeBuffer(length: flags, options: .storageModePrivate),
                  let work = source.device.makeBuffer(length: flags, options: .storageModePrivate)
            else { throw Failure.allocation }
            self.previous = previous
            self.dirty = dirty
            self.work = work
            tiles = MTLSize(width: nx, height: ny, depth: 1)
            format = source.pixelFormat
        }
    }

    private final class Completion: @unchecked Sendable {
        private let lock = NSLock()
        private var ready = false
        var succeeded: Bool { lock.withLock { ready } }
        func finish(_ status: MTLCommandBufferStatus) {
            lock.withLock { ready = status == .completed }
        }
    }

    private let device: MTLDevice
    private let channels: Int
    private let layers: [MTLComputePipelineState]
    private var scratch: Scratch?
    private let compare, expand: MTLComputePipelineState?
    private var masks: Masks?
    private var last: Completion?

    func invalidate() { last = nil }

    #if DEBUG
    // Exposed only in debug builds for an independent mask readback.
    var workMaskForTesting: MTLBuffer? { masks?.work }
    var previousLumaForTesting: MTLBuffer? { masks?.previous }
    #endif

    init(device: MTLDevice, channels: Int, selective: Bool = false, resourcePrefix: String = "FSRCNNX") throws {
        guard !selective || channels == 16 else { throw Failure.invalidChannels }
        guard channels == 8 || channels == 16 else { throw Failure.invalidChannels }
        guard let url = Bundle.module.url(forResource: "\(resourcePrefix)-\(channels)",
                                          withExtension: "metal", subdirectory: "Neural") else {
            throw Failure.missingModel
        }
        self.device = device
        self.channels = channels
        var source = try String(contentsOf: url, encoding: .utf8)
        if selective {
            guard let changes = Bundle.module.url(forResource: "Changes", withExtension: "metal",
                                                  subdirectory: "Neural") else { throw Failure.missingModel }
            source = "#define LD_SELECTIVE 1\n" + source + "\n" + (try String(contentsOf: changes, encoding: .utf8))
        }
        let library = try device.makeLibrary(source: source, options: nil)
        if selective {
            guard let detect = library.makeFunction(name: "compareLuma"),
                  let grow = library.makeFunction(name: "expandChanges") else { throw Failure.missingKernel }
            compare = try device.makeComputePipelineState(function: detect)
            expand = try device.makeComputePipelineState(function: grow)
        } else {
            compare = nil
            expand = nil
        }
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
            masks = nil
            invalidate()
        }
        if compare != nil, masks?.format != source.pixelFormat {
            masks = try Masks(source)
            invalidate()
        }

        guard let encoder = command.makeComputeCommandEncoder(dispatchType: .serial) else { throw Failure.encoder }
        encoder.label = "FSRCNNX \(channels)"
        let grid = MTLSize(width: source.width, height: source.height, depth: 1)
        let group = MTLSize(width: 16, height: 8, depth: 1)
        if let masks, let compare, let expand {
            // Every accepted command owns its own completion token. A command
            // discarded before commit cannot publish a usable reference.
            let cold: UInt32 = last?.succeeded == true ? 0 : 1
            let token = Completion()
            last = token
            command.addCompletedHandler { token.finish($0.status) }
            var layout = SIMD4<UInt32>(UInt32(masks.tiles.width), UInt32(masks.tiles.height), cold, 0)
            encoder.setComputePipelineState(compare)
            encoder.setTexture(source, index: 0)
            encoder.setBuffer(masks.previous, offset: 0, index: 0)
            encoder.setBuffer(masks.dirty, offset: 0, index: 1)
            encoder.setBytes(&layout, length: MemoryLayout.size(ofValue: layout), index: 2)
            encoder.dispatchThreadgroups(masks.tiles, threadsPerThreadgroup: group)
            encoder.setComputePipelineState(expand)
            encoder.setBuffer(masks.work, offset: 0, index: 0)
            encoder.dispatchThreads(masks.tiles, threadsPerThreadgroup: group)
            // Serial dispatch and tracked resources keep the current frame's
            // mask at buffer(0) through all six layers.
        }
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
