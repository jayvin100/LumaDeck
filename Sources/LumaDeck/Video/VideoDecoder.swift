import Foundation
import VideoToolbox
import QuartzCore

/// A standalone profile can arrive before the last picture using the old
/// configuration. Stage it until a random-access picture activates it.
struct HEVCProfile {
    private var sets: [UInt8: Data] = [:]
    private var headerSEI: [Data] = []
    private(set) var hdr = StaticHDR()

    mutating func stage(_ unit: HEVCAccessUnit) -> [Data]? {
        if !unit.parameters.isEmpty {
            // Repeated inline parameter sets do not replace the profile.
            // Picture SEI stays in the sample and overrides the defaults
            // without becoming part of the hardware session configuration.
            if unit.parameters[32] != nil &&
                (unit.picture == nil || unit.parameters.contains { sets[$0.key] != $0.value }) {
                headerSEI = []
                hdr = StaticHDR()
            }
            sets.merge(unit.parameters) { _, new in new }
        }
        if !unit.headerSEI.isEmpty {
            headerSEI = unit.headerSEI
            hdr.merge(unit.hdr)
        }
        guard unit.randomAccess, sets.count == 3 else { return nil }
        return [32, 33, 34].compactMap { sets[$0] } + headerSEI
    }
}

/// Input and finish are serialized by the session owner. VT may complete on
/// another thread, including before the submit call returns. Callbacks must
/// enqueue any shutdown request and return without waiting for the owner.
final class VideoDecoder {
    private let generation: UInt64
    private let measure: Measure
    private let delivery: VideoDelivery
    private let failure: @Sendable (String) -> Void
    private var nextSequence: UInt64 = 1
    private var stopped = false
    private var profile = HEVCProfile()
    private var pictureHDR = StaticHDR()
    private var active: HardwareSession?
    private let capacity = DispatchSemaphore(value: 4)

    init(generation: UInt64, measure: @escaping Measure,
         output: @escaping @Sendable (VideoFrame) -> Void,
         failure: @escaping @Sendable (String) -> Void) {
        self.generation = generation
        self.measure = measure
        self.failure = failure
        delivery = VideoDelivery(output: output)
    }

    @discardableResult
    func push(_ bytes: UnsafeRawBufferPointer, arrival: Double, onAdmissionWait: ((Double) -> Void)? = nil) -> Bool {
        guard !stopped else { return false }
        let sequence = nextSequence
        let event: @Sendable (FrameEvent) -> Void = { [measure, generation] in
            measure($0, sequence, arrival, generation)
        }
        do {
            guard let unit = try HEVCAccessUnit(bytes) else {
                nextSequence &+= 1
                event(.received)
                event(.rejected)
                return false
            }
            let configuration = profile.stage(unit)
            // Profile headers are configuration, never frames. libchiaki can
            // deliver a new header just before flushing the previous picture.
            guard let picture = unit.picture else { return true }
            nextSequence &+= 1
            event(.received)
            if let configuration {
                pictureHDR = profile.hdr
                if active?.configuration != configuration {
                    drain()
                    active = try HardwareSession(configuration: configuration)
                }
            }
            guard let active else {
                event(.rejected)
                return false
            }
            // VideoToolbox does not always expose in-band HDR10 SEI as attachments.
            // Snapshot the active values per picture before asynchronous submission.
            pictureHDR.merge(unit.hdr)
            let metadata = pictureHDR
            // The live API has no PTS. This is a synthetic decode-order clock
            // for low-delay I/P input only. All latency uses the host arrival.
            let timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 60),
                presentationTimeStamp: CMTime(value: Int64(bitPattern: sequence - 1), timescale: 60),
                decodeTimeStamp: .invalid)
            let sample = try CMSampleBuffer(dataBuffer: picture, formatDescription: active.format,
                numSamples: 1, sampleTimings: [timing], sampleSizes: [picture.dataLength])

            // Backpressure only if VT falls behind. Dropping a compressed P
            // frame here would invalidate later pictures which depend on it.
            if capacity.wait(timeout: .now()) == .timedOut {
                let start = CACurrentMediaTime()
                let admitted = capacity.wait(timeout: .now() + .milliseconds(250))
                onAdmissionWait?(CACurrentMediaTime() - start)
                guard admitted == .success else {
                    stopped = true
                    event(.failed)
                    failure("Hardware decoder stalled.")
                    return false
                }
            }
            let status = VTDecompressionSessionDecodeFrame(active.session, sampleBuffer: sample,
                flags: ._EnableAsynchronousDecompression, infoFlagsOut: nil) {
                [capacity, delivery, generation, failure, format = active.format, expected = active.pixelFormat]
                status, flags, image, _, _ in
                defer { capacity.signal() }
                if status != noErr {
                    event(.failed)
                    failure("HEVC decompression failed (\(status)).")
                    return
                }
                if flags.contains(.frameDropped) {
                    event(.rejected)
                    return
                }
                guard let image, CVPixelBufferGetPixelFormatType(image) == expected,
                      CVPixelBufferGetPlaneCount(image) == 2 else {
                    event(.failed)
                    failure("Unexpected hardware decoder surface.")
                    return
                }
                // Keep the original immutable buffer and its attachments.
                // The renderer can consult format extensions for missing tags.
                event(.decoded)
                let frame = VideoFrame(buffer: image, sequence: sequence, arrival: arrival,
                                       generation: generation, format: format, staticHDR: metadata)
                if !delivery.offer(frame) { event(.rejected) }
            }
            guard status == noErr else {
                // VT never invokes the handler when submission itself fails.
                capacity.signal()
                throw DecodeError("HEVC submission", status)
            }
            return true
        } catch {
            if sequence == nextSequence {
                nextSequence &+= 1
                event(.received)
            }
            event(.failed)
            failure(error.localizedDescription)
            return false
        }
    }

    func finish() {
        stopped = true
        drain()
        profile = HEVCProfile()
    }

    private func drain() {
        guard let active else { return }
        let status = VTDecompressionSessionWaitForAsynchronousFrames(active.session)
        VTDecompressionSessionInvalidate(active.session)
        self.active = nil
        if status != noErr { failure("HEVC drain failed (\(status)).") }
    }
}

/// Late callbacks may complete out of order. Serialize publication, but never
/// hold this lock while waiting for VT. Gaps are allowed after decode.
final class VideoDelivery: @unchecked Sendable {
    private let lock = NSLock()
    private var last: UInt64 = 0
    private let output: @Sendable (VideoFrame) -> Void

    init(output: @escaping @Sendable (VideoFrame) -> Void) { self.output = output }

    func offer(_ frame: VideoFrame) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard frame.sequence > last else { return false }
        last = frame.sequence
        output(frame)
        return true
    }
}

private struct DecodeError: LocalizedError {
    let errorDescription: String?
    init(_ operation: String, _ status: OSStatus) {
        errorDescription = "\(operation) failed (\(status))."
    }
}

private struct HardwareSession {
    let configuration: [Data]
    let format: CMFormatDescription
    let session: VTDecompressionSession
    let pixelFormat: OSType

    init(configuration: [Data]) throws {
        self.configuration = configuration
        format = try CMFormatDescription(hevcParameterSets: configuration, nalUnitHeaderLength: 4)
        let fullRange = CMFormatDescriptionGetExtension(format,
            extensionKey: kCMFormatDescriptionExtension_FullRangeVideo) as? Bool ?? false
        pixelFormat = fullRange ? kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
                                : kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        let output: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: pixelFormat,
            kCVPixelBufferMetalCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any]
        ]
        let spec = [kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder: true]
        var decoder: VTDecompressionSession?
        let status = VTDecompressionSessionCreate(allocator: nil, formatDescription: format,
            decoderSpecification: spec as CFDictionary,
            imageBufferAttributes: output as CFDictionary, outputCallback: nil,
            decompressionSessionOut: &decoder)
        guard status == noErr, let decoder else { throw DecodeError("Hardware HEVC setup", status) }
        var hardware: Unmanaged<CFTypeRef>?
        let check = VTSessionCopyProperty(decoder,
            key: kVTDecompressionPropertyKey_UsingHardwareAcceleratedVideoDecoder,
            allocator: nil, valueOut: &hardware)
        guard check == noErr, hardware?.takeRetainedValue() as? Bool == true else {
            VTDecompressionSessionInvalidate(decoder)
            throw DecodeError("Hardware HEVC verification", check)
        }
        // RealTime and per-frame HDR propagation both default to true.
        // Do not combine RealTime with MaximizePowerEfficiency.
        VTSessionSetProperty(decoder, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(decoder, key: kVTDecompressionPropertyKey_PropagatePerFrameHDRDisplayMetadata,
                            value: kCFBooleanTrue)
        session = decoder
    }
}
