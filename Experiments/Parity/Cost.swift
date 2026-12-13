import CoreVideo
import Foundation
import Metal
import QuartzCore

// One decoded image at a time. Pair the same CVPixelBuffer across both
// renderers. Measure complete host render-to-finish calls with ready inputs.
// The source is unpaced, so this isolates capacity, not application latency.
private final class PairedCost: @unchecked Sendable {
    let target: MTLTexture
    let timed: Bool
    private var native = [Double](), original = [Double]()
    private var count = 0

    init(device: MTLDevice, timed: Bool) {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float,
                                                         width: 3024, height: 1701, mipmapped: false)
        d.storageMode = .private
        d.usage = .renderTarget
        guard let target = device.makeTexture(descriptor: d) else { stop("Missing matched render target") }
        self.target = target
        self.timed = timed
    }

    private func stage(_ b: CVPixelBuffer) {
        guard CVPixelBufferLockBaseAddress(b, .readOnly) == kCVReturnSuccess else { stop("Cannot map input") }
        defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
        guard let y = CVPixelBufferGetBaseAddressOfPlane(b, 0), let uv = CVPixelBufferGetBaseAddressOfPlane(b, 1),
              hq_stage(y, CVPixelBufferGetBytesPerRowOfPlane(b, 0), uv, CVPixelBufferGetBytesPerRowOfPlane(b, 1))
        else { stop("HQ upload failed") }
    }

    func run(_ frame: VideoFrame, lab: PairingLab) throws {
        guard frame.sequence == UInt64(count + 1) else { stop("Nonconsecutive source") }
        let color = try lab.validate(frame)
        stage(frame.buffer)
        let planes = try VideoPlanes(frame.buffer, color: color, cache: lab.cache)
        let measured = timed && count >= 120
        // Invert the order for each picture on the next loop. Within each
        // visit, each path goes first on exactly half of the pictures.
        let nativeFirst = (count + count / 120).isMultiple(of: 2)
        for index in 0..<2 {
            let useNative = (index == 0) == nativeFirst
            let start = measured ? CACurrentMediaTime() : 0
            if useNative {
                guard let command = lab.queue.makeCommandBuffer() else { stop("Missing Metal command") }
                let y = try lab.scaler.encode(planes.luma, into: command)
                try lab.renderer.encode(luma: y, chroma: planes.chroma, uniforms: color.uniforms,
                                        into: target, command: command)
                command.commit()
                withExtendedLifetime(planes) { command.waitUntilCompleted() }
                guard command.status == .completed else { stop("Metal pass failed") }
            } else {
                guard hq_render_ready() else { stop("HQ render failed or required pass missing") }
            }
            if measured {
                let ms = (CACurrentMediaTime() - start) * 1_000
                guard ms.isFinite && ms > 0 else { stop("Invalid elapsed time") }
                if useNative { native.append(ms) } else { original.append(ms) }
            }
        }
        count += 1
    }

    func finish(clip: String) throws {
        guard count == (timed ? 600 : 120) else { stop("Incomplete paired input") }
        if timed {
            guard native.count == 480, original.count == native.count else { stop("Missing pairs") }
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            let data = try encoder.encode(["playbackMS": native, "hqMS": original])
            print("paired", clip, String(decoding: data, as: UTF8.self))
        }
        print("Verified both renderers on \(count) pairs of identical decoded inputs from \(clip).")
    }
}

extension PairingLab {
    func compareCost(_ source: Replay, clip: String, timed: Bool) throws {
        let costs = PairedCost(device: queue.device, timed: timed)
        let decoder = VideoDecoder(generation: 1, measure: { event, _, _, _ in
            switch event {
            case .failed, .rejected: stop("Paired decoder error")
            default: break
            }
        }, output: { [self] frame in
            do { try autoreleasepool { try costs.run(frame, lab: self) } }
            catch { stop("Paired rendering failed \(error)") }
            done.signal()
        }, failure: { stop($0) })
        for index in 0..<(timed ? 600 : 120) {
            let submitted = source.withUnit(at: index % 120) { decoder.push($0, arrival: CACurrentMediaTime()) }
            guard submitted, done.wait(timeout: .now() + 30) == .success else { stop("Paired decode stalled") }
        }
        decoder.finish()
        try costs.finish(clip: clip)
    }
}
