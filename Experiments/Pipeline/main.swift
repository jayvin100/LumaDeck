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
    let reference: NeuralScaler?
    let fx: FX?
    let cubic: Cubic?
    let appearance: Appearance?
    let truth: Truth?
    let challenger: Challenger.Upscale?
    private var readback: MTLBuffer?
    private let accuracy: Bool
    private var worstRMSE = 0.0, maxDifference = 0.0
    let name: String

    // VideoDelivery serializes output. Read these only after decoder.finish().
    var gpu = Timing(), pipeline = Timing(), decoded = Timing()
    // Only the synthetic lab retains individual samples. Flush after the trial.
    private var rawGPU = [Double](), rawWait = [Double]()
    var pictures = 0
    var metadata = 0

    init(mode: Quality, comparePixels: Bool = false, accuracy: Bool = false,
         metalFX: Bool = false, filter: Bool = false, compareRGB: Bool = false,
         candidate: Challenger? = nil, score: Bool = false) throws {
        self.accuracy = accuracy
        guard let device = MTLCreateSystemDefaultDevice(), let commands = device.makeCommandQueue()
        else { stop("Metal device unavailable") }
        queue = commands
        var result: CVMetalTextureCache?
        guard CVMetalTextureCacheCreate(nil, nil, device, nil, &result) == kCVReturnSuccess, let result
        else { stop("Texture cache unavailable") }
        cache = result
        name = candidate?.rawValue ?? (metalFX ? "MetalFX" : filter ? "Cubic" : mode.rawValue)
        challenger = try candidate?.make(device)
        truth = score ? try Truth(device: device) : nil
        cubic = filter ? try Cubic(device: device) : nil
        fx = metalFX ? try FX(device: device) : nil
        appearance = compareRGB ? try Appearance(device: device) : nil
        compositor = try VideoCompositor(device: device)
        scaler = mode == .direct ? nil : try NeuralScaler(device: device, channels: mode == .spatial ? 8 : 16, selective: mode == .playback)
        reference = comparePixels || accuracy || compareRGB ? try NeuralScaler(device: device, channels: 16,
            resourcePrefix: accuracy ? "FP32" : "FSRCNNX") : nil
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float,
            width: 3024, height: 1964, mipmapped: false)
        desc.usage = compareRGB || score ? [.renderTarget, .shaderRead] : .renderTarget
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
        let luma = try challenger?(planes.luma, command) ?? scaler?.encode(planes.luma, into: command) ?? planes.luma
        if let cubic {
            cubic.encode(planes: planes, color: color, target: target, command: command)
        } else if let fx {
            try fx.encode(planes: planes, color: color, compositor: compositor, target: target, command: command)
        } else {
            try compositor.encode(luma: luma, chroma: planes.chroma, uniforms: color.uniforms,
                                  into: target, command: command)
        }
        try truth?.encode(target, index: pictures, command: command)
        if let appearance, let reference {
            let expected = try reference.encode(planes.luma, into: command)
            try compositor.encode(luma: expected, chroma: planes.chroma, uniforms: color.uniforms,
                                  into: appearance.reference, command: command)
            appearance.encode(target, command: command)
        } else if let reference {
            // Verification only. Never include the reference or readback in a timed command.
            let expected = try reference.encode(planes.luma, into: command)
            guard luma.width == expected.width, luma.height == expected.height,
                  let blit = command.makeBlitCommandEncoder() else { stop("Luma comparison failed") }
            let pitch = luma.width * 2
            let bytes = pitch * luma.height
            if readback == nil { readback = queue.device.makeBuffer(length: bytes * 2, options: .storageModeShared) }
            guard let readback else { stop("Cannot allocate verification buffer") }
            for (i, texture) in [luma, expected].enumerated() {
                blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: .init(),
                          sourceSize: MTLSize(width: luma.width, height: luma.height, depth: 1),
                          to: readback, destinationOffset: i * bytes, destinationBytesPerRow: pitch,
                          destinationBytesPerImage: bytes)
            }
            blit.endEncoding()
        }
        command.commit()
        withExtendedLifetime(planes) { command.waitUntilCompleted() }
        let waitReturn = CACurrentMediaTime()
        guard command.status == .completed, command.gpuStartTime > 0, command.gpuEndTime > command.gpuStartTime
        else { stop("Invalid GPU result") }
        truth?.collect(index: pictures)
        appearance?.collect()
        if let readback {
            let bytes = luma.width * luma.height * 2
            let p = readback.contents()
            if accuracy {
                let count = bytes / MemoryLayout<Float16>.stride
                let a = p.assumingMemoryBound(to: Float16.self)
                let b = p.advanced(by: bytes).assumingMemoryBound(to: Float16.self)
                var sum = 0.0, peak = 0.0
                for i in 0..<count {
                    let difference = abs(Double(Float(a[i])) - Double(Float(b[i])))
                    sum += difference * difference
                    peak = max(peak, difference)
                }
                guard sum.isFinite else { stop("Non-finite luma") }
                worstRMSE = max(worstRMSE, sqrt(sum / Double(count)))
                maxDifference = max(maxDifference, peak)
            } else if memcmp(p, p.advanced(by: bytes), bytes) != 0 {
                stop("Reconstruction differs from the full 16-channel result on frame \(pictures + 1)")
            }
        }
        pictures += 1
        let elapsed = 1000 * (command.gpuEndTime - command.gpuStartTime)
        if pictures > 120 {
            rawGPU.append(elapsed)
            rawWait.append(1000 * (waitReturn - frame.arrival))
        }
        gpu.add(elapsed)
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
        rawGPU.reserveCapacity(total)
        rawWait.reserveCapacity(total)
        let limiter = Counter(total)
        player.play(loop: true, submit: { bytes, arrival in
            guard limiter.take() else { return false }
            self.truth?.observe(bytes)
            return decoder.push(bytes, arrival: arrival)
        }, ended: {
            decoder.finish()
            done.signal()
        })
        guard done.wait(timeout: .now() + Double(total) / 20 + (accuracy ? 75 : 10)) == .success, pictures == total else {
            stop("Incomplete replay")
        }
        truth?.report()
        if repetitions > 0 {
            let raw = try JSONEncoder().encode(["gpuMS": rawGPU, "arrivalToWaitReturnMS": rawWait])
            print("raw", String(decoding: raw, as: UTF8.self))
        }
        if let appearance {
            appearance.report(pictures)
        } else if accuracy {
            print("Compared with FP32 math and FP16 maps. Worst frame RMSE \(worstRMSE), peak difference \(maxDifference)")
        } else if reference != nil { print("Bit-identical 3840×2160 luma on \(pictures) decoded frames") }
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
    guard args.count == 4 else { stop("Expected a renderer, fixture path and operation") }
    let fx = args[1] == "MetalFX"
    let filter = args[1] == "Cubic"
    let candidate = Challenger(rawValue: args[1])
    let score = args[3] == "truth"
    if score && URL(fileURLWithPath: args[2]).standardizedFileURL != URL(fileURLWithPath: ".build/reference.hevc").standardizedFileURL {
        stop("Only the generated reference clip has matching high-resolution frames")
    }
    guard let mode = Quality(rawValue: fx || filter || candidate != nil ? "Direct" : args[1]) else {
        stop("Expected a fixed renderer")
    }
    let compareRGB = args[3] == "appearance"
    let timed = args[3] == "bench"
    let exact = args[3] == "exact" && (mode == .playback || candidate == .strips)
    let accuracy = args[3] == "accuracy" && (mode == .playback || mode == .advanced || candidate == .strips)
    guard args[3] == "verify" || score || exact || accuracy || compareRGB || (timed && ProcessInfo.processInfo.environment["LUMADECK_BENCHMARK"] == "1")
    else { stop("Use the idle gate") }
    let trial = try Trial(mode: mode, comparePixels: exact, accuracy: accuracy, metalFX: fx, filter: filter, compareRGB: compareRGB,
                          candidate: candidate, score: score)
    try trial.play(URL(fileURLWithPath: args[2]), repetitions: timed ? 3 : 0)
} catch {
    stop("Pipeline check failed \(error)")
}
