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

    @discardableResult
    mutating func reset(generation: UInt64) -> VideoFrame? {
        let retired = pending
        self.generation = generation
        pending = nil
        newest = nil
        return retired
    }

    mutating func offer(_ frame: VideoFrame) -> Bool {
        guard generation == frame.generation, newest.map({ frame.sequence > $0 }) ?? true else { return false }
        newest = frame.sequence
        pending = frame
        return true
    }

    /// Color metadata is inspected outside the lock. Do not consume a
    /// different frame if a reset or another offer won the race.
    mutating func takeIfCurrent(_ candidate: VideoFrame) -> VideoFrame? {
        guard generation == candidate.generation, pending?.sequence == candidate.sequence else { return nil }
        return take()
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
        let viewport = Self.viewport(width: luma.width, height: luma.height,
                                     targetWidth: target.width, targetHeight: target.height)
        // Preserve the black bars whenever any pixel lies outside the viewport.
        let fillsTarget = viewport.width == Double(target.width) && viewport.height == Double(target.height)
        pass.colorAttachments[0].loadAction = fillsTarget ? .dontCare : .clear
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1)
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else {
            throw RenderError("Could not create a video render pass.")
        }
        encoder.setRenderPipelineState(pipeline)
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
    private var headroom: Float = 0
    private var content: (nits: Float, declared: Bool)?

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
    var labHoldDrawableAt: UInt64?
    var labMinimumDuration: CFTimeInterval?
    /// Per picture: how long the preceding picture must have been on screen, or nil to present at once.
    var labMinimumDurationFor: ((UInt64) -> CFTimeInterval?)?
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
        layer.isOpaque = true
        layer.displaySyncEnabled = true
        layer.allowsNextDrawableTimeout = true
    }

    /// The display's current EDR headroom, read on the main thread.
    func setHeadroom(_ value: Float) { lock.withLock { headroom = value } }
    /// The current stream's HDR peak in cd/m², and whether the stream declared it. Nil for SDR.
    var contentPeak: (nits: Float, declared: Bool)? { lock.withLock { content } }

    func reset(generation: UInt64) {
        let retired = lock.withLock { mailbox.reset(generation: generation) }
        if let retired { measure(.cancelled, retired.sequence, retired.arrival, retired.generation) }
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
            guard frame.generation == mailbox.generation else { return (.cancelled, frame) }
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

    #if LUMADECK_LAB
    // Driver timestamps for consecutive command buffers can overlap.
    // Count their union. A drawable wait between them is not GPU work.
    static func coveredMS(_ aStart: Double, _ aEnd: Double, _ bStart: Double, _ bEnd: Double) -> Double {
        let overlap = max(0, min(aEnd, bEnd) - max(aStart, bStart))
        return 1000 * ((aEnd - aStart) + (bEnd - bStart) - overlap)
    }

    private static func duration(_ command: MTLCommandBuffer) -> Double? {
        let start = command.gpuStartTime, end = command.gpuEndTime
        guard command.status == .completed, start > 0, end > start else { return nil }
        return 1000 * (end - start)
    }
    #endif

    private func drawNext() {
        let (pending, mode) = lock.withLock { (mailbox.take(), quality) }
        guard let frame = pending else { finished(); return }
        draw(frame, mode: mode, acquired: nil)
    }

    /// A newly acquired target may be handed off once before encoding. This
    /// keeps one slot in flight and guarantees progress under continuous load.
    private func draw(_ frame: VideoFrame, mode: Quality, acquired: CAMetalDrawable?) {
        let sequence = frame.sequence, arrival = frame.arrival, generation = frame.generation
        let event: @Sendable (FrameEvent) -> Void = { [measure] value in
            measure(value, sequence, arrival, generation)
        }
        let current = { self.lock.withLock { self.mailbox.generation == generation && self.quality == mode } }
        var submitted = false
        var transferred = false
        defer { if !submitted && !transferred { finished() } }

        do {
            guard mode != failedQuality else { event(.failed); return }
            let model = try scaler(for: mode)
            let color = try VideoColor(frame)
            if output != color.output {
                model?.invalidate()
                try DispatchQueue.main.sync { try color.output.apply(to: self.layer) }
                output = color.output
                let peak = color.output.hdr ? (color.output.peak * 100, color.output.declaredPeak != nil) : nil
                lock.withLock { content = peak }
            }
            let planes = try VideoPlanes(frame.buffer, color: color, cache: cache)
            guard let reconstruction = commands.makeCommandBuffer() else {
                throw RenderError("Could not create a Metal command buffer.")
            }
            func scale() throws -> MTLTexture {
                #if LUMADECK_LAB
                if mode == .direct, let labUpscale {
                    return try labUpscale(planes.luma, reconstruction)
                }
                #endif
                return try model?.encode(planes.luma, into: reconstruction) ?? planes.luma
            }
            guard current() else { event(.cancelled); return }
            #if LUMADECK_LAB
            let command: MTLCommandBuffer
            let early: MTLTexture?
            let completion: DispatchGroup?
            if labSplit && (model != nil || labUpscale != nil) {
                guard let composition = commands.makeCommandBuffer() else {
                    throw RenderError("Could not allocate split composition.")
                }
                command = composition
                early = try scale()
                let group = DispatchGroup()
                group.enter()
                reconstruction.addCompletedHandler { [planes] _ in
                    withExtendedLifetime(planes) { group.leave() }
                }
                completion = group
                reconstruction.commit()
            } else {
                early = nil
                completion = nil
                command = reconstruction
            }
            // A discarded draw owns the slot until its early GPU work drains.
            // Successful split frames enqueue composition on the same ordered
            // queue immediately. Neither command waits for a CPU round trip.
            defer { if !submitted { completion?.wait() } }
            #else
            let command = reconstruction
            #endif
            let waitStart = CACurrentMediaTime()
            guard let drawable = acquired ?? layer.nextDrawable() else { event(.failed); return }
            #if LUMADECK_LAB
            if labHoldDrawableAt == sequence && acquired == nil { Thread.sleep(forTimeInterval: 0.04) }
            #endif
            let waitMS = acquired == nil ? (CACurrentMediaTime() - waitStart) * 1000 : 0
            // Display waits sometimes outlast an entire source period. If a
            // newer frame arrived while blocked, let it take this slot instead.
            guard current() else { event(.cancelled); return }
            #if LUMADECK_LAB
            let preserve = labKeepFresh && CACurrentMediaTime() - arrival < 1.0 / 120
            #else
            let preserve = false
            #endif
            if acquired == nil, !preserve, !skippedAfterWait,
               let candidate = lock.withLock({ mailbox.pending }) {
                #if LUMADECK_LAB
                let canTransfer = completion == nil
                #else
                let canTransfer = true
                #endif
                // The layer has already been configured. A different output
                // needs its own drawable after the main-thread EDR change.
                if canTransfer, (try? VideoColor(candidate).output) == color.output,
                   let newer = lock.withLock({ quality == mode && mailbox.generation == generation
                       ? mailbox.takeIfCurrent(candidate) : nil }) {
                    event(.replacedAfterWait(waitMS: waitMS))
                    transferred = true
                    draw(newer, mode: mode, acquired: drawable)
                    return
                }
                skippedAfterWait = true
                #if LUMADECK_LAB
                if let completion {
                    completion.wait()
                    guard let ms = Self.duration(reconstruction) else { event(.failed); return }
                    labDiscardedGPU?(sequence, ms)
                }
                #endif
                event(.replacedAfterWait(waitMS: waitMS))
                return
            }
            skippedAfterWait = false // guarantee progress even under continuous overload
            // An abandoned command must never replace the last successful
            // selective-reuse token. Encode only after accepting this drawable.
            #if LUMADECK_LAB
            let y = try early ?? scale()
            #else
            let y = try scale()
            #endif
            var uniforms = color.uniforms
            if color.output.hdr {
                uniforms.tone = ToneMap.uniform(peak: color.output.peak, headroom: lock.withLock { headroom })
            }
            #if LUMADECK_LAB
            if ColorOutput.labSystemToneMap { uniforms.tone = SIMD4(repeating: 0) }
            #endif
            try compositor.encode(luma: y, chroma: planes.chroma, uniforms: uniforms,
                                  into: drawable.texture, command: command)
            guard current() else { event(.cancelled); return }

            // Presentation can arrive independently of completion. Its handler must
            // not retain the decoder's surfaces or capture the drawable itself.
            drawable.addPresentedHandler { shown in
                let time = shown.presentedTime
                event(time > 0 ? .presented(at: time) : .skipped)
            }
            #if LUMADECK_LAB
            let first = completion == nil ? nil : reconstruction
            #endif
            command.addCompletedHandler { [weak self, planes] completed in
                #if LUMADECK_LAB
                if let completion, let first, let self {
                    completion.notify(queue: self.worker) {
                        defer { self.finished() }
                        withExtendedLifetime(planes) {
                            guard Self.duration(first) != nil, Self.duration(completed) != nil
                            else { event(.failed); return }
                            event(.completed(gpuMS: Self.coveredMS(first.gpuStartTime, first.gpuEndTime,
                                                                    completed.gpuStartTime, completed.gpuEndTime),
                                             waitMS: waitMS, gpuEnd: completed.gpuEndTime))
                        }
                    }
                    return
                }
                #endif
                withExtendedLifetime(planes) {
                    if completed.status == .completed {
                        let start = completed.gpuStartTime, end = completed.gpuEndTime
                        let ms = start > 0 && end > start ? 1000 * (end - start) : 0
                        event(.completed(gpuMS: ms, waitMS: waitMS, gpuEnd: end))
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
            if let duration = labMinimumDuration ?? labMinimumDurationFor?(sequence) {
                command.present(drawable, afterMinimumDuration: duration)
            } else if let target = labPresentationTime?(sequence) {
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
