// Feed the real decoder and rendering components with the same paced HEVC frames.
// This executable deliberately waits for offscreen GPU completion. The app never does.
import Foundation
import CoreVideo
import CoreMedia
import Metal
import QuartzCore

extension Bundle {
    static var module: Bundle { .main }
}

func stop(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

final class Trial: @unchecked Sendable {
    let queue: MTLCommandQueue
    let cache: CVMetalTextureCache
    let target: MTLTexture
    let compositor: VideoCompositor
    let scaler: NeuralScaler?
    let name: String

    // VideoDelivery serializes output. Read these only after decoder.finish().
    var gpu = Timing(), pipeline = Timing(), decoded = Timing()
    var pictures = 0
    var metadata = 0

    init(mode: Quality) throws {
        guard let device = MTLCreateSystemDefaultDevice(), let commands = device.makeCommandQueue()
        else { stop("Metal device unavailable") }
        queue = commands
        var result: CVMetalTextureCache?
        guard CVMetalTextureCacheCreate(nil, nil, device, nil, &result) == kCVReturnSuccess, let result
        else { stop("Texture cache unavailable") }
        cache = result
        name = mode.rawValue
        compositor = try VideoCompositor(device: device)
        scaler = mode == .direct ? nil : try NeuralScaler(device: device, channels: mode == .advanced ? 16 : 8)
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float,
            width: 3024, height: 1964, mipmapped: false)
        desc.usage = .renderTarget
        desc.storageMode = .private
        guard let output = device.makeTexture(descriptor: desc) else { stop("Surface allocation failed") }
        target = output
    }

    func encode(_ frame: VideoFrame) throws {
        let delivery = CACurrentMediaTime()
        let color = try VideoColor(frame)
        let visible = CVImageBufferGetCleanRect(frame.buffer)
        func tag(_ key: CFString) -> String? {
            (CVBufferCopyAttachment(frame.buffer, key, nil)
                ?? frame.format.flatMap { CMFormatDescriptionGetExtension($0, extensionKey: key) }) as? String
        }
        guard tag(kCVImageBufferColorPrimariesKey) == kCVImageBufferColorPrimaries_ITU_R_2020 as String,
              tag(kCVImageBufferYCbCrMatrixKey) == kCVImageBufferYCbCrMatrix_ITU_R_2020 as String,
              tag(kCVImageBufferTransferFunctionKey) == kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String,
              color.output.hdr, color.output.primaries == CGColorSpace.extendedLinearITUR_2020 as String,
              CVPixelBufferGetPixelFormatType(frame.buffer) == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
              CVPixelBufferGetWidth(frame.buffer) == 1920, CVPixelBufferGetHeight(frame.buffer) == 1080,
              visible == CGRect(x: 0, y: 0, width: 1920, height: 1080) else {
            stop("Fixture did not reach the renderer as 1920×1080 x420 BT.2020 PQ with full aperture.")
        }
        // Compare the actual big-endian payloads against Scripts/fixture.py.
        let mastering = Data([0x21,0x34,0x9b,0xaa,0x19,0x96,0x08,0xfc,0x8a,0x48,0x39,0x08,
                              0x3d,0x13,0x40,0x42,0x00,0x98,0x96,0x80,0x00,0x00,0x00,0x01])
        guard color.output.displayInfo == mastering, color.output.contentInfo == Data([3,232,1,144])
        else { stop("Static HDR10 metadata did not reach the compositor unchanged") }
        metadata += 1
        let planes = try VideoPlanes(frame.buffer, color: color, cache: cache)
        guard let command = queue.makeCommandBuffer() else { stop("No command buffer") }
        let luma = try scaler?.encode(planes.luma, into: command) ?? planes.luma
        try compositor.encode(luma: luma, chroma: planes.chroma, uniforms: color.uniforms,
                              into: target, command: command)
        command.commit()
        withExtendedLifetime(planes) { command.waitUntilCompleted() }
        let waitReturn = CACurrentMediaTime()
        guard command.status == .completed, command.gpuStartTime > 0, command.gpuEndTime > command.gpuStartTime
        else { stop("Invalid GPU result") }
        pictures += 1
        gpu.add(1000 * (command.gpuEndTime - command.gpuStartTime))
        decoded.add(1000 * (delivery - frame.arrival))
        pipeline.add(1000 * (waitReturn - frame.arrival))
    }

    func play(_ url: URL, repetitions: Int) throws {
        let player = try Replay(url: url)
        guard player.count == 120 else { stop("Use the 120-frame generated fixture") }
        let decoder = VideoDecoder(generation: 1, measure: { event, _, _, _ in
            if case .failed = event { stop("Decode failed") }
            if case .rejected = event { stop("Rejected picture") }
        }, output: { [self] frame in
            do { try autoreleasepool { try self.sample(frame) } }
            catch { stop("Render error \(error)") }
        }, failure: { stop($0) })
        let done = DispatchSemaphore(value: 0)
        // First entire clip is a warmup. The same decoder and Metal allocations
        // remain in place. The reference fixture begins each pass with an IDR.
        let total = (1 + repetitions) * player.count
        let limiter = Counter(total)
        player.play(loop: true, submit: { bytes, arrival in
            guard limiter.take() else { return false }
            return decoder.push(bytes, arrival: arrival)
        }, ended: {
            decoder.finish()
            done.signal()
        })
        guard done.wait(timeout: .now() + Double(total) / 20 + 10) == .success, pictures == total else {
            stop("Incomplete replay")
        }
        print("\(name) verified \(pictures) P010 PQ frames, both HDR10 metadata blocks on \(metadata)")
    }

    func sample(_ frame: VideoFrame) throws {
        if pictures > 0 && pictures.isMultiple(of: 120) {
            gpu = Timing()
            decoded = Timing()
            pipeline = Timing()
        }
        try encode(frame)
        if pictures > 120 && pictures.isMultiple(of: 120) {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            let data = try encoder.encode(["gpuMS": gpu.summary, "arrivalToCallbackMS": decoded.summary,
                                           "arrivalToWaitReturnMS": pipeline.summary])
            print(name, "sample", pictures / 120 - 1, String(decoding: data, as: UTF8.self))
        }
    }
}

final class Counter: @unchecked Sendable {
    private var remaining: Int
    init(_ count: Int) { remaining = count }
    // Replay calls submit from a single serial queue.
    func take() -> Bool {
        guard remaining > 0 else { return false }
        remaining -= 1
        return true
    }
}

do {
    let args = CommandLine.arguments
    guard args.count == 4, let mode = Quality(rawValue: args[1]), mode != .adaptive else {
        stop("Expected Direct, Spatial or Advanced, fixture path and verify or bench")
    }
    let timed = args[3] == "bench"
    guard args[3] == "verify" || (timed && ProcessInfo.processInfo.environment["LUMADECK_BENCHMARK"] == "1")
    else { stop("Use the idle gate") }
    let trial = try Trial(mode: mode)
    try trial.play(URL(fileURLWithPath: args[2]), repetitions: timed ? 3 : 0)
} catch {
    stop("Pipeline check failed \(error)")
}
