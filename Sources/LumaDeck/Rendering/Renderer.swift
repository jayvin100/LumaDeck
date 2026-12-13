import Foundation
import CoreVideo
import Metal
import QuartzCore

/// One pending image, even while nextDrawable is blocked or a model compiles.
/// Callers serialize access. Keep the high-water mark after consuming an image.
struct RenderMailbox {
    private(set) var generation: UInt64 = 0
    private(set) var pending: VideoFrame?
    private var newest: UInt64?

    mutating func reset(generation: UInt64) {
        self.generation = generation
        pending = nil
        newest = nil
    }

    mutating func offer(_ frame: VideoFrame) -> Bool {
        guard generation == frame.generation, newest.map({ frame.sequence > $0 }) ?? true else { return false }
        newest = frame.sequence
        pending = frame
        return true
    }

    mutating func take() -> VideoFrame? {
        defer { pending = nil }
        return pending
    }
}

/// Core Video uses the wrapper's lifetime to decide when a surface is recyclable.
struct VideoPlanes: @unchecked Sendable {
    let buffer: CVPixelBuffer
    let y, uv: CVMetalTexture
    let luma, chroma: MTLTexture

    init(_ buffer: CVPixelBuffer, color: VideoColor, cache: CVMetalTextureCache) throws {
        func map(_ index: Int, _ format: MTLPixelFormat) throws -> (CVMetalTexture, MTLTexture) {
            var view: CVMetalTexture?
            let status = CVMetalTextureCacheCreateTextureFromImage(
                nil, cache, buffer, nil, format, CVPixelBufferGetWidthOfPlane(buffer, index),
                CVPixelBufferGetHeightOfPlane(buffer, index), index, &view)
            guard status == kCVReturnSuccess, let view, let texture = CVMetalTextureGetTexture(view) else {
                throw RenderError("Video plane \(index) could not be mapped to Metal (\(status)).")
            }
            return (view, texture)
        }
        self.buffer = buffer
        (y, luma) = try map(0, color.lumaFormat)
        (uv, chroma) = try map(1, color.chromaFormat)
    }
}

/// Shared by onscreen presentation and offscreen correctness tests.
struct VideoCompositor {
    private let pipeline: MTLRenderPipelineState

    init(device: MTLDevice) throws {
        guard let url = Bundle.module.url(forResource: "Video", withExtension: "metal") else {
            throw RenderError("Missing the Video.metal resource.")
        }
        let library = try device.makeLibrary(source: String(contentsOf: url, encoding: .utf8), options: nil)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "videoVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "videoFragment")
        descriptor.colorAttachments[0].pixelFormat = .rgba16Float
        pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
    }

    static func viewport(width: Int, height: Int, targetWidth: Int, targetHeight: Int) -> MTLViewport {
        let w = Double(targetWidth), h = Double(targetHeight)
        let scale = min(w / Double(width), h / Double(height))
        let videoW = max(1, (Double(width) * scale).rounded())
        let videoH = max(1, (Double(height) * scale).rounded())
        return MTLViewport(originX: floor((w - videoW) / 2), originY: floor((h - videoH) / 2),
                           width: videoW, height: videoH, znear: 0, zfar: 1)
    }

    func encode(luma: MTLTexture, chroma: MTLTexture, uniforms: ColorUniforms,
                into target: MTLTexture, command: MTLCommandBuffer) throws {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1)
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else {
            throw RenderError("Could not create a video render pass.")
        }
        encoder.setRenderPipelineState(pipeline)
        let viewport = Self.viewport(width: luma.width, height: luma.height,
                                     targetWidth: target.width, targetHeight: target.height)
        encoder.setViewport(viewport)
        encoder.setScissorRect(MTLScissorRect(x: Int(viewport.originX), y: Int(viewport.originY),
                                              width: Int(viewport.width), height: Int(viewport.height)))
        encoder.setFragmentTexture(luma, index: 0)
        encoder.setFragmentTexture(chroma, index: 1)
        var params = uniforms
        encoder.setFragmentBytes(&params, length: MemoryLayout<ColorUniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }
}

final class Renderer: @unchecked Sendable {
    private let layer: CAMetalLayer
    private let commands: MTLCommandQueue
    private let cache: CVMetalTextureCache
    private let compositor: VideoCompositor
    private let measure: Measure
    private let failure: @Sendable (UInt64, String) -> Void

    // The lock never spans Metal, display waits, or external callbacks.
    private let lock = NSLock()
    private var mailbox = RenderMailbox()
    private var busy = false
    private var quality: Quality = .playback

    // Only the serial worker encodes or changes model state.
    private let worker = DispatchQueue(label: "LumaDeck.Video", qos: .userInteractive)
    private var scalers: [Quality: NeuralScaler] = [:]
    private var output: ColorOutput?
    private var failedQuality: Quality?
    private var skippedAfterWait = false

    #if LUMADECK_LAB
    // Configure once before prepare(). Only the render worker invokes these.
    var labUpscale: ((MTLTexture, MTLCommandBuffer) throws -> MTLTexture)?
    var labPresentationTime: ((UInt64) -> CFTimeInterval)?
    var labSplit = false
    var labKeepFresh = false
    var labDiscardedGPU: ((UInt64, Double) -> Void)?
    #endif

    init(layer: CAMetalLayer, measure: @escaping Measure,
         failure: @escaping @Sendable (UInt64, String) -> Void) throws {
        guard let device = MTLCreateSystemDefaultDevice(), let commands = device.makeCommandQueue() else {
            throw RenderError("Metal is unavailable.")
        }
        var cache: CVMetalTextureCache?
        guard CVMetalTextureCacheCreate(nil, nil, device, nil, &cache) == kCVReturnSuccess, let cache else {
            throw RenderError("Could not create a Core Video Metal texture cache.")
        }
        self.cache = cache
        self.commands = commands
        self.layer = layer
        self.measure = measure
        self.failure = failure
        compositor = try VideoCompositor(device: device)
        layer.device = device
        layer.pixelFormat = .rgba16Float
        layer.framebufferOnly = true
        layer.displaySyncEnabled = true
        layer.allowsNextDrawableTimeout = true
    }

    func reset(generation: UInt64) {
        lock.withLock { mailbox.reset(generation: generation) }
        // A previous GPU submission still owns its slot until completion.
    }

    /// Prewarm on the worker. Completion runs on main on success only.
    func prepare(_ quality: Quality, completion: @escaping @Sendable () -> Void) {
        lock.withLock {
            self.quality = quality
            let generation = mailbox.generation
            worker.async { [weak self] in
                self?.prewarm(generation, completion: completion)
            }
        }
    }

    private func prewarm(_ generation: UInt64, completion: @escaping @Sendable () -> Void) {
        // Only start playback after the matching generation has prewarmed.
        let mode = lock.withLock { mailbox.generation == generation ? quality : nil }
        guard let mode else { return }
        do {
            failedQuality = nil
            try scaler(for: mode)?.invalidate()
        } catch {
            failedQuality = mode
            if lock.withLock({ mailbox.generation == generation && quality == mode }) {
                failure(generation, error.localizedDescription)
                return
            }
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.lock.withLock({ self.mailbox.generation == generation }) else { return }
            if self.lock.withLock({ self.quality != mode }) {
                self.worker.async { [weak self] in self?.prewarm(generation, completion: completion) }
            } else {
                completion()
            }
        }
    }

    private func scaler(for mode: Quality) throws -> NeuralScaler? {
        if let ready = scalers[mode] { return ready }
        #if LUMADECK_LAB
        if mode == .direct { return nil }
        let channels = mode == .spatial ? 8 : 16
        #else
        let channels = 16
        #endif
        let model = try NeuralScaler(device: commands.device, channels: channels, selective: mode == .playback)
        scalers[mode] = model
        return model
    }

    func offer(_ frame: VideoFrame) {
        let discarded: (FrameEvent, VideoFrame)? = lock.withLock {
            let displaced = mailbox.pending
            guard mailbox.offer(frame) else { return (.rejected, frame) }
            scheduleLocked()
            return displaced.map { (.replaced, $0) }
        }
        if let (event, old) = discarded { measure(event, old.sequence, old.arrival, old.generation) }
    }

    private func scheduleLocked() {
        guard !busy, mailbox.pending != nil else { return }
        busy = true
        worker.async { [weak self] in autoreleasepool { self?.drawNext() } }
    }

    private func finished() {
        lock.withLock {
            busy = false
            scheduleLocked()
        }
    }

    private func drawNext() {
        let (pending, mode) = lock.withLock { (mailbox.take(), quality) }
        guard let frame = pending else { finished(); return }
        let sequence = frame.sequence, arrival = frame.arrival, generation = frame.generation
        let event: @Sendable (FrameEvent) -> Void = { [measure] value in
            measure(value, sequence, arrival, generation)
        }
        let current = { self.lock.withLock { self.mailbox.generation == generation && self.quality == mode } }
        var submitted = false
        defer { if !submitted { finished() } }

        do {
            guard mode != failedQuality else { event(.failed); return }
            let model = try scaler(for: mode)
            let color = try VideoColor(frame)
            if output != color.output {
                model?.invalidate()
                try DispatchQueue.main.sync { try color.output.apply(to: self.layer) }
                output = color.output
            }
            let planes = try VideoPlanes(frame.buffer, color: color, cache: cache)
            guard let reconstruction = commands.makeCommandBuffer() else {
                throw RenderError("Could not create a Metal command buffer.")
            }
            #if LUMADECK_LAB
            let y: MTLTexture
            if mode == .direct, let labUpscale {
                y = try labUpscale(planes.luma, reconstruction)
            } else {
                y = try model?.encode(planes.luma, into: reconstruction) ?? planes.luma
            }
            #else
            let y = try model?.encode(planes.luma, into: reconstruction) ?? planes.luma
            #endif
            guard current() else { event(.rejected); return }
            #if LUMADECK_LAB
            let command: MTLCommandBuffer
            let acquired: CAMetalDrawable?
            let reconstructionMS: Double
            if labSplit && (model != nil || labUpscale != nil) {
                // Overlap reconstruction with drawable acquisition. Drain the
                // first command before any exit can release the planes or slot.
                reconstruction.commit()
                acquired = layer.nextDrawable()
                reconstruction.waitUntilCompleted()
                let start = reconstruction.gpuStartTime, end = reconstruction.gpuEndTime
                guard reconstruction.status == .completed, start > 0, end > start,
                      let composition = commands.makeCommandBuffer() else {
                    throw RenderError("Split reconstruction failed or timing unavailable.")
                }
                reconstructionMS = 1000 * (end - start)
                command = composition
            } else {
                acquired = layer.nextDrawable()
                reconstructionMS = 0
                command = reconstruction
            }
            #else
            let command = reconstruction
            let acquired = layer.nextDrawable()
            let reconstructionMS = 0.0
            #endif
            guard let drawable = acquired else { event(.failed); return }
            // Display waits sometimes outlast an entire source period. If a
            // newer frame arrived while blocked, let it take this slot instead.
            guard current() else { event(.rejected); return }
            #if LUMADECK_LAB
            let preserve = labKeepFresh && CACurrentMediaTime() - arrival < 1.0 / 120
            #else
            let preserve = false
            #endif
            if !preserve, !skippedAfterWait, lock.withLock({ mailbox.pending != nil }) {
                skippedAfterWait = true
                #if LUMADECK_LAB
                if reconstructionMS > 0 { labDiscardedGPU?(sequence, reconstructionMS) }
                #endif
                event(.replacedAfterWait)
                return
            }
            skippedAfterWait = false // guarantee progress even under continuous overload
            try compositor.encode(luma: y, chroma: planes.chroma, uniforms: color.uniforms,
                                  into: drawable.texture, command: command)
            guard current() else { event(.rejected); return }

            // Presentation can arrive independently of completion. Its handler must
            // not retain the decoder's surfaces or capture the drawable itself.
            drawable.addPresentedHandler { shown in
                let time = shown.presentedTime
                event(time > 0 ? .presented(at: time) : .skipped)
            }
            command.addCompletedHandler { [weak self, planes] completed in
                withExtendedLifetime(planes) {
                    if completed.status == .completed {
                        let start = completed.gpuStartTime, end = completed.gpuEndTime
                        let ms = start > 0 && end > start ? reconstructionMS + 1000 * (end - start) : 0
                        event(.completed(gpuMS: ms))
                    } else {
                        event(.failed)
                        if let self, self.lock.withLock({ self.mailbox.generation == generation }) {
                            self.failure(generation, completed.error?.localizedDescription ?? "GPU rendering failed.")
                        }
                    }
                }
                self?.finished()
            }
            #if LUMADECK_LAB
            if let target = labPresentationTime?(sequence) {
                command.present(drawable, atTime: target)
            } else {
                command.present(drawable)
            }
            #else
            command.present(drawable)
            #endif
            submitted = true
            event(.submitted)
            command.commit()
        } catch {
            event(.failed)
            if current() { failure(generation, error.localizedDescription) }
        }
    }
}
