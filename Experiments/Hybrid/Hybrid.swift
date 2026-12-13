import Foundation
import Metal

/// Standalone lab only. Use a single ordered command queue and consume the
/// returned texture in the same command. A new instance starts a new sequence.
final class Hybrid {
    private enum Failure: Error {
        case missingFunction(String), invalidInput, allocation, encoder
    }

    private struct Storage {
        let format: MTLPixelFormat
        let tiles: MTLSize
        let feature, ping, pong, model, result: MTLTexture
        let work, previous, observation, anyChange, state, plan: MTLBuffer

        init(_ source: MTLTexture) throws {
            let device = source.device
            let width = source.width, height = source.height
            format = source.pixelFormat
            let nx = (width + 15) / 16, ny = (height + 7) / 8
            tiles = MTLSize(width: nx, height: ny, depth: 1)

            func buffer(_ count: Int) throws -> MTLBuffer {
                guard let value = device.makeBuffer(length: count * 4, options: .storageModePrivate)
                else { throw Failure.allocation }
                return value
            }
            previous = try buffer(width * height)
            observation = try buffer(nx * ny)
            anyChange = try buffer(1)
            state = try buffer(nx * ny)
            plan = try buffer(nx * ny)
            work = try buffer(nx * ny)

            func texture(features: Bool) throws -> MTLTexture {
                let scale = features ? 1 : 2
                let desc = MTLTextureDescriptor.texture2DDescriptor(
                    pixelFormat: features ? .rgba16Float : .r16Float,
                    width: width * scale, height: height * scale, mipmapped: false)
                if features {
                    desc.textureType = .type2DArray
                    desc.arrayLength = 4
                }
                desc.storageMode = .private
                desc.usage = [.shaderRead, .shaderWrite]
                guard let value = device.makeTexture(descriptor: desc) else { throw Failure.allocation }
                return value
            }
            feature = try texture(features: true)
            ping = try texture(features: true)
            pong = try texture(features: true)
            model = try texture(features: false)
            result = try texture(features: false)
        }
    }

    private let device: MTLDevice
    private let detect, decide, plan, expand, resolve: MTLComputePipelineState
    private let layers: [MTLComputePipelineState]
    private var storage: Storage?
    private var last: MTLCommandBuffer?
    #if HYBRID_CHECK
    var forceDense = false
    var maskForCheck: MTLBuffer? { storage?.work }
    var stateForCheck: MTLBuffer? { storage?.state }
    #endif

    init(device: MTLDevice) throws {
        self.device = device
        let model = try String(contentsOfFile: ".build/hybrid/FSRCNNX-16.metal", encoding: .utf8)
        let policy = try String(contentsOfFile: "Experiments/Hybrid/Hybrid.metal", encoding: .utf8)
        let library = try device.makeLibrary(source: "#define LD_SELECTIVE 1\n" + model + "\n" + policy,
                                             options: nil)
        func pipeline(_ name: String) throws -> MTLComputePipelineState {
            guard let function = library.makeFunction(name: name) else { throw Failure.missingFunction(name) }
            return try device.makeComputePipelineState(function: function)
        }
        detect = try pipeline("hybridDetect")
        decide = try pipeline("hybridDecide")
        plan = try pipeline("hybridPlan")
        expand = try pipeline("hybridExpand")
        resolve = try pipeline("hybridResolve")
        layers = try (0..<6).map { try pipeline("layer\($0)") }
    }

    func encode(_ source: MTLTexture, into command: MTLCommandBuffer) throws -> MTLTexture {
        guard source.textureType == .type2D, source.width <= 8192, source.height <= 8192,
              source.device.registryID == device.registryID, command.device.registryID == device.registryID,
              source.pixelFormat == .r16Unorm || source.pixelFormat == .r8Unorm
        else { throw Failure.invalidInput }
        if storage?.feature.width != source.width || storage?.feature.height != source.height ||
            storage?.format != source.pixelFormat {
            storage = try Storage(source)
            last = nil
        }
        guard let s = storage, let encoder = command.makeComputeCommandEncoder(dispatchType: .serial)
        else { throw Failure.encoder }
        encoder.label = "Hybrid luma"
        let size = MTLSize(width: source.width, height: source.height, depth: 1)
        let group = MTLSize(width: 16, height: 8, depth: 1)
        // A discarded, failed or unfinished encode cannot authorize reuse.
        let cold: UInt32 = last?.status == .completed ? 0 : 1
        last = command
        var layout = SIMD4<UInt32>(UInt32(s.tiles.width), UInt32(s.tiles.height), cold, 0)
        #if HYBRID_CHECK
        layout.w = forceDense ? 1 : 0
        #endif
        encoder.setBytes(&layout, length: MemoryLayout.size(ofValue: layout), index: 6)
        for (index, value) in [s.work, s.previous, s.observation, s.anyChange, s.state, s.plan].enumerated() {
            encoder.setBuffer(value, offset: 0, index: index)
        }
        encoder.setComputePipelineState(detect)
        encoder.setTexture(source, index: 0)
        encoder.dispatchThreadgroups(s.tiles, threadsPerThreadgroup: group)
        for stage in [decide, plan, expand] {
            encoder.setComputePipelineState(stage)
            encoder.dispatchThreads(s.tiles, threadsPerThreadgroup: group)
        }

        func layer(_ number: Int, _ input: MTLTexture, _ output: MTLTexture) {
            encoder.setComputePipelineState(layers[number])
            encoder.setTexture(input, index: 0)
            encoder.setTexture(output, index: 1)
            encoder.dispatchThreads(size, threadsPerThreadgroup: group)
        }
        layer(0, source, s.feature)
        layer(1, s.feature, s.ping)
        layer(2, s.ping, s.pong)
        layer(3, s.pong, s.ping)
        encoder.setTexture(s.feature, index: 2)
        layer(4, s.ping, s.pong)
        layer(5, s.pong, s.model)

        encoder.setComputePipelineState(resolve)
        encoder.setTexture(source, index: 0)
        encoder.setTexture(s.model, index: 1)
        encoder.setTexture(s.result, index: 2)
        encoder.dispatchThreads(size, threadsPerThreadgroup: group)
        encoder.endEncoding()
        return s.result
    }
}
