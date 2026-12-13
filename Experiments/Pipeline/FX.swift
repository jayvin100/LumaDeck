import Foundation
import Metal
import MetalFX

/// An offline challenger to the entire neural stage. Convert each real P010
/// image to extended linear BT.2020, scale in HDR, then letterbox in a pass
/// compatible with framebuffer-only drawables. No CPU image transfers.
final class FX {
    private let engine: MTLFXSpatialScaler
    private let input, scaled: MTLTexture
    private let place: MTLRenderPipelineState

    init(device: MTLDevice) throws {
        let d = MTLFXSpatialScalerDescriptor()
        d.inputWidth = 1920
        d.inputHeight = 1080
        d.outputWidth = 3024
        d.outputHeight = 1701
        d.colorTextureFormat = .rgba16Float
        d.outputTextureFormat = .rgba16Float
        d.colorProcessingMode = .hdr
        guard MTLFXSpatialScalerDescriptor.supportsDevice(device),
              let fx = d.makeSpatialScaler(device: device) else { stop("No HDR MetalFX scaler") }
        engine = fx
        input = Self.surface(device, 1920, 1080, fx.colorTextureUsage.union(.renderTarget))
        scaled = Self.surface(device, 3024, 1701, fx.outputTextureUsage.union(.shaderRead))
        fx.colorTexture = input
        fx.inputContentWidth = input.width
        fx.inputContentHeight = input.height
        fx.outputTexture = scaled
        let source = """
        #include <metal_stdlib>
        using namespace metal;
        vertex float4 triangle(uint i [[vertex_id]]) {
            return float4(float2((i << 1) & 2, i & 2) * 2.0f - 1.0f, 0, 1);
        }
        fragment half4 present(float4 p [[position]], texture2d<half, access::read> image [[texture(0)]]) {
            return half4(image.read(uint2(p.xy) - uint2(0, 131)).rgb, 1.0h);
        }
        """
        let library = try device.makeLibrary(source: source, options: nil)
        let render = MTLRenderPipelineDescriptor()
        render.vertexFunction = library.makeFunction(name: "triangle")
        render.fragmentFunction = library.makeFunction(name: "present")
        render.colorAttachments[0].pixelFormat = .rgba16Float
        place = try device.makeRenderPipelineState(descriptor: render)
    }

    static func surface(_ device: MTLDevice, _ w: Int, _ h: Int, _ usage: MTLTextureUsage) -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
        d.usage = usage
        d.storageMode = .private
        guard let surface = device.makeTexture(descriptor: d) else { stop("Cannot allocate HDR target") }
        return surface
    }

    func encode(planes: VideoPlanes, color: VideoColor, compositor: VideoCompositor,
                target: MTLTexture, command: MTLCommandBuffer) throws {
        try compositor.encode(luma: planes.luma, chroma: planes.chroma, uniforms: color.uniforms,
                              into: input, command: command)
        engine.encode(commandBuffer: command)
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1)
        pass.colorAttachments[0].storeAction = .store
        guard let draw = command.makeRenderCommandEncoder(descriptor: pass) else { stop("No placement encoder") }
        draw.setRenderPipelineState(place)
        draw.setViewport(MTLViewport(originX: 0, originY: 131, width: 3024, height: 1701, znear: 0, zfar: 1))
        draw.setScissorRect(MTLScissorRect(x: 0, y: 131, width: 3024, height: 1701))
        draw.setFragmentTexture(scaled, index: 0)
        draw.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        draw.endEncoding()
    }
}

/// Compare final RGB, including chroma and resampling. The dense implementation
/// provides a reference appearance, not a ground-truth high-resolution image.
final class Appearance {
    let reference: MTLTexture
    private let state: MTLComputePipelineState
    private let sums: MTLBuffer
    private var sum = 0.0, peak = 0.0, over = 0.0, negative = 0.0
    private let groups = 3024 / 16 * 1701

    init(device: MTLDevice) throws {
        reference = FX.surface(device, 3024, 1964, [.renderTarget, .shaderRead])
        let options = MTLCompileOptions()
        options.mathMode = .safe
        let library = try device.makeLibrary(source: """
        #include <metal_stdlib>
        using namespace metal;
        // Express differences as full-range ten-bit PQ steps per RGB channel.
        float3 pq(float3 rgb) {
            float3 v = pow(max(rgb, 0.f) * 0.01f, 2610.f / 16384.f);
            return 1023.f * pow((3424.f / 4096.f + 2413.f / 128.f * v) /
                                (1.f + 2392.f / 128.f * v), 2523.f / 32.f);
        }
        kernel void evaluate(texture2d<float, access::read> a [[texture(0)]],
                             texture2d<float, access::read> b [[texture(1)]],
                             device float4 *records [[buffer(0)]], uint i [[thread_position_in_grid]]) {
            uint2 origin = uint2((i % 189) * 16, 131 + i / 189);
            float4 record = 0;
            for (uint j=0; j<16; ++j) {
                uint2 p = origin + uint2(j, 0);
                float3 actual = a.read(p).rgb, ref = b.read(p).rgb;
                if (!all(isfinite(actual)) || !all(isfinite(ref))) {
                    records[i] = float4(INFINITY);
                    return;
                }
                float3 difference = abs(pq(actual) - pq(ref));
                record.x += dot(difference, difference);
                record.y = max(record.y, max(difference.x, max(difference.y, difference.z)));
                record.z += float(any(difference > 4.0f));
                record.w += float(any(actual < 0.0f));
            }
            records[i] = record;
        }
        """, options: options)
        guard let kernel = library.makeFunction(name: "evaluate"),
              let results = device.makeBuffer(length: groups * 16, options: .storageModeShared) else {
            stop("No appearance comparator")
        }
        sums = results
        state = try device.makeComputePipelineState(function: kernel)
    }

    func encode(_ candidate: MTLTexture, command: MTLCommandBuffer) {
        guard let test = command.makeComputeCommandEncoder() else { stop("No comparison encoder") }
        test.setComputePipelineState(state)
        test.setTexture(candidate, index: 0)
        test.setTexture(reference, index: 1)
        test.setBuffer(sums, offset: 0, index: 0)
        test.dispatchThreads(MTLSize(width: groups, height: 1, depth: 1),
                             threadsPerThreadgroup: MTLSize(width: 128, height: 1, depth: 1))
        test.endEncoding()
    }

    func collect() {
        let data = sums.contents().assumingMemoryBound(to: SIMD4<Float>.self)
        for i in 0..<groups {
            sum += Double(data[i].x)
            peak = max(peak, Double(data[i].y))
            over += Double(data[i].z)
            negative += Double(data[i].w)
        }
        guard sum.isFinite else { stop("Non-finite RGB") }
    }

    func report(_ count: Int) {
        let pixels = Double(groups * 16 * count)
        print("RGB PQ steps vs dense, RMSE \(sqrt(sum/(3*pixels))), peak \(peak), fraction above four \(over/pixels), negative \(negative/pixels)")
    }
}
