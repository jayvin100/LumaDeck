import CoreVideo
import CryptoKit
import Foundation
import Metal

extension Bundle { static var module: Bundle { .main } }

func stop(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

// One outstanding frame. Both arms consume the very same buffer.
// Neither path opens a window, starts a session or reads a saved registration.
final class PairingLab: @unchecked Sendable {
    let native, hq: Truth
    let renderer: VideoCompositor
    let scaler: NeuralScaler
    let queue: MTLCommandQueue
    let cache: CVMetalTextureCache
    let linear, pq: MTLTexture
    let pixels: MTLBuffer
    let done = DispatchSemaphore(value: 0)

    init() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let commands = device.makeCommandQueue(),
              let staging = device.makeBuffer(length: 3024 * 1701 * 8, options: .storageModeShared)
        else { stop("GPU unavailable") }
        queue = commands
        pixels = staging
        var result: CVMetalTextureCache?
        guard CVMetalTextureCacheCreate(nil, nil, device, nil, &result) == kCVReturnSuccess,
              let result else { stop("No Core Video texture cache") }
        cache = result
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float,
            width: 3024, height: 1964, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .private
        guard let output = device.makeTexture(descriptor: desc) else { stop("No linear target") }
        linear = output
        desc.pixelFormat = .rgba16Unorm
        desc.usage = .shaderRead
        guard let reference = device.makeTexture(descriptor: desc) else { stop("No PQ target") }
        pq = reference
        renderer = try VideoCompositor(device: device)
        scaler = try NeuralScaler(device: device, channels: 16, selective: true)
        native = try Truth(device: device)
        hq = try Truth(device: device, encodedPQ: true)
    }

    func renderHQ(_ buffer: CVPixelBuffer) {
        guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { stop("Cannot map P010") }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let y = CVPixelBufferGetBaseAddressOfPlane(buffer, 0),
              let c = CVPixelBufferGetBaseAddressOfPlane(buffer, 1),
              hq_frame(y, CVPixelBufferGetBytesPerRowOfPlane(buffer, 0),
                       c, CVPixelBufferGetBytesPerRowOfPlane(buffer, 1), pixels.contents())
        else { stop("HQ failed or required FSRCNNX passes absent") }
    }

    func validate(_ frame: VideoFrame) throws -> VideoColor {
        let b = frame.buffer
        let color = try VideoColor(frame)
        guard CVPixelBufferGetPixelFormatType(b) == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
              CVPixelBufferGetWidth(b) == 1920, CVPixelBufferGetHeight(b) == 1080,
              CVImageBufferGetCleanRect(b) == CGRect(x: 0, y: 0, width: 1920, height: 1080),
              color.output.hdr, color.output.primaries == CGColorSpace.extendedLinearITUR_2020 as String,
              color.output.contentInfo == Data([3,232,1,144]),
              color.output.displayInfo == Data([0x21,0x34,0x9b,0xaa,0x19,0x96,0x08,0xfc,0x8a,0x48,0x39,0x08,
                  0x3d,0x13,0x40,0x42,0,0x98,0x96,0x80,0,0,0,1]),
              color.uniforms.sampling.x == 0.5 / 1920, color.uniforms.sampling.y == 0 else {
            stop("Expected left-sited Main10 HDR reference")
        }
        return color
    }

    func compare(_ frame: VideoFrame) throws {
        let color = try validate(frame)
        let b = frame.buffer
        renderHQ(b)
        guard let command = queue.makeCommandBuffer(), let blit = command.makeBlitCommandEncoder()
        else { stop("Cannot stage reference") }
        blit.copy(from: pixels, sourceOffset: 0, sourceBytesPerRow: 3024 * 8,
                  sourceBytesPerImage: pixels.length, sourceSize: MTLSize(width: 3024, height: 1701, depth: 1),
                  to: pq, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: 0, y: 131, z: 0))
        blit.endEncoding()
        let planes = try VideoPlanes(b, color: color, cache: cache)
        let luma = try scaler.encode(planes.luma, into: command)
        try renderer.encode(luma: luma, chroma: planes.chroma, uniforms: color.uniforms,
                            into: linear, command: command)
        let index = Int(frame.sequence - 1)
        try native.encode(linear, index: index, command: command)
        try hq.encode(pq, index: index, command: command)
        command.commit()
        withExtendedLifetime(planes) { command.waitUntilCompleted() }
        guard command.status == .completed else { stop("Metal command failed") }
        native.collect(index: index)
        hq.collect(index: index)
    }

    func run() throws {
        let flags = Array(CommandLine.arguments.dropFirst())
        let fixed = flags == ["--fixed-peak"]
        let paired = flags.count == 2 && ["--check-cost", "--cost"].contains(flags[0]) &&
                     ["fixture", "motion", "reference"].contains(flags[1])
        let timed = flags.first == "--cost"
        guard flags.isEmpty || fixed || paired else { stop("Unknown parity arguments") }
        guard !timed || ProcessInfo.processInfo.environment["LUMADECK_BENCHMARK"] == "1"
        else { stop("Use the idle gate") }
        let clip = paired ? flags[1] : "reference"
        let source = try Replay(url: URL(fileURLWithPath: ".build/\(clip).hevc"))
        let shader = try Data(contentsOf: URL(fileURLWithPath: "Experiments/Neural/Models/FSRCNNX_x2_16-0-4-1.glsl"))
        let digest = SHA256.hash(data: shader).map { String(format: "%02x", $0) }.joined()
        guard source.count == 120, digest == "d5a24a271e5d9a3f7f7a053b150c460a44c25b3cf7f770857d57cc3a2e1c9965",
              shader.withUnsafeBytes({ hq_begin($0.baseAddress, $0.count, fixed) }) else { stop("Invalid HQ setup") }
        defer { hq_end() }
        if paired {
            try compareCost(source, clip: clip, timed: timed)
            return
        }
        let decoder = VideoDecoder(generation: 1, measure: { event, _, _, _ in
            if case .rejected = event { stop("Rejected picture") }
            if case .failed = event { stop("Decode failed") }
        }, output: { [self] frame in
            do { try autoreleasepool { try compare(frame) } }
            catch { stop("Comparison failed: \(error)") }
            done.signal()
        }, failure: { stop($0) })
        for i in 0..<source.count {
            let submitted = source.withUnit(at: i) { bytes in
                native.observe(bytes)
                hq.observe(bytes)
                return decoder.push(bytes, arrival: Double(i + 1))
            }
            guard submitted, done.wait(timeout: .now() + 30) == .success else { stop("Missing picture") }
        }
        decoder.finish()
        native.report(label: "LumaDeck")
        hq.report(label: fixed ? "HQ + Advanced fixed peak" : "HQ + Advanced shader")
    }
}

do { try PairingLab().run() } catch { stop("Parity lab: \(error)") }
