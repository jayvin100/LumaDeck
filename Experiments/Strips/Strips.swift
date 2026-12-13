import Foundation
import Metal

/// Offscreen experiment. Preserve all six layers and only shrink the three
/// feature maps. Each command finishes all strips before sampling the result.
final class Strips {
    static let rows = 64
    // Four mapping layers plus the output convolution each need one row
    // above and below. Extraction reads the full source at its global origin.
    static let halo = 5
    private static let height = rows + 2 * halo

    private let layers: [MTLComputePipelineState]
    private let feature, ping, pong, output: MTLTexture

    init(device: MTLDevice) throws {
        guard let url = Bundle.main.url(forResource: "Strips-16", withExtension: "metal", subdirectory: "Neural")
        else { throw RenderError("Missing strip kernels") }
        let source = try String(contentsOf: url, encoding: .utf8)
        let library = try device.makeLibrary(source: source, options: nil)
        layers = try (0..<6).map { i in
            guard let f = library.makeFunction(name: "layer\(i)") else { throw RenderError("Missing strip layer") }
            return try device.makeComputePipelineState(function: f)
        }

        func make(_ result: Bool = false) throws -> MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: result ? .r16Float : .rgba16Float,
                width: result ? 3840 : 1920, height: result ? 2160 : Self.height, mipmapped: false)
            if !result { d.textureType = .type2DArray; d.arrayLength = 4 }
            d.storageMode = .private
            d.usage = [.shaderRead, .shaderWrite]
            guard let t = device.makeTexture(descriptor: d) else { throw RenderError("No strip texture") }
            return t
        }
        feature = try make()
        ping = try make()
        pong = try make()
        output = try make(true)
    }

    func encode(_ source: MTLTexture, into command: MTLCommandBuffer) throws -> MTLTexture {
        guard source.width == 1920, source.height == 1080, source.pixelFormat == .r16Unorm,
              let encoder = command.makeComputeCommandEncoder(dispatchType: .serial) else {
            throw RenderError("Strip lab requires a 1920×1080 Main10 luma plane")
        }
        encoder.label = "FSRCNNX 16 strips"
        let group = MTLSize(width: 16, height: 8, depth: 1)
        func dispatch(_ layer: Int, _ input: MTLTexture, _ result: MTLTexture, _ rows: Int = Strips.height) {
            encoder.setComputePipelineState(layers[layer])
            encoder.setTexture(input, index: 0)
            encoder.setTexture(result, index: 1)
            encoder.dispatchThreads(MTLSize(width: source.width, height: rows, depth: 1), threadsPerThreadgroup: group)
        }
        for row in stride(from: 0, to: source.height, by: Self.rows) {
            // Pin the last slab to the real image edge. All intermediate
            // clamp-to-edge samples then see the correct physical last row.
            let origin = min(max(0, row - Self.halo), source.height - Self.height)
            let count = min(Self.rows, source.height - row)
            var offsets = SIMD4(UInt32(origin), UInt32(row - origin), UInt32(row), 0)
            encoder.setBytes(&offsets, length: MemoryLayout.size(ofValue: offsets), index: 1)
            dispatch(0, source, feature)
            dispatch(1, feature, ping)
            dispatch(2, ping, pong)
            dispatch(3, pong, ping)
            encoder.setTexture(feature, index: 2)
            dispatch(4, ping, pong)
            dispatch(5, pong, output, count)
        }
        encoder.endEncoding()
        return output
    }
}
