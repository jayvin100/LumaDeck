import CTransport
import Foundation

final class PairCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    func cancel() { lock.withLock { stopped = true } }
    var cancelled: Bool { lock.withLock { stopped } }
}

/// Count overlapping producer pauses without retaining event traces. Video
/// includes transport headers. Audio is the synchronous Opus PCM callback.
/// A paired gap by itself cannot identify the network or any other cause.
struct MediaPauses {
    struct Side {
        var last: Double?
        var gap: ClosedRange<Double>?

        mutating func observe(_ now: Double) -> Bool {
            let prior = last
            guard let prior else { last = now; return false }
            guard now >= prior else { return false }
            last = now
            let delta = now - prior
            guard delta > 0.040 else { return false }
            gap = prior...now
            return true
        }
    }

    private var video = Side(), audio = Side()
    private(set) var paired = 0

    mutating func observe(video isVideo: Bool, at now: Double) {
        let ended = isVideo ? video.observe(now) : audio.observe(now)
        guard ended, let a = audio.gap, let v = video.gap,
              min(a.upperBound, v.upperBound) - max(a.lowerBound, v.lowerBound) >= 0.020 else { return }
        paired += 1
        audio.gap = nil
        video.gap = nil
    }
}

/// One instance per attempt so callbacks from old decoders cannot extend life.
final class MediaHealth: @unchecked Sendable {
    private let lock = NSLock()
    private var lastPacket: Double?
    private var lastPicture: Double?
    private var packets = 0
    private var lastAudio: Double?
    private var audioGapsOver25ms = 0
    private var concealments = 0, decoderMisses = 0
    private var pauses = MediaPauses()
    private var totalVideoBytes = 0
    private var bytes = 0
    private var intervalStart: Double?
    private var lostFrames = 0, recoveredFrames = 0, fecFailures = 0

    // Video queue residence is included in assembly. Counter deltas are
    // section-local, and pairs span sections only on a continuous stream.
    struct Receiver: Encodable {
        var frames = 0, matched = 0, repairs = 0, noParity = 0
        var expiries = 0, skippedPackets = 0, queueOver4ms = 0
        var assemblyMS = 0.0, queueMS = 0.0
        var pairs = 0, deliveryGaps = 0, gapsWithQueue4ms = 0, gapsWithFirstPacketGap = 0
        var targets = 0, rtts = 0, losses = 0
        var targetSum = 0.0, rttSum = 0.0, lossSum = 0.0

        func since(_ old: Self) -> Self {
            Self(frames: frames - old.frames, matched: matched - old.matched,
                 repairs: repairs - old.repairs, noParity: noParity - old.noParity,
                 expiries: expiries - old.expiries, skippedPackets: skippedPackets - old.skippedPackets,
                 queueOver4ms: queueOver4ms - old.queueOver4ms,
                 assemblyMS: assemblyMS - old.assemblyMS, queueMS: queueMS - old.queueMS,
                 pairs: pairs - old.pairs, deliveryGaps: deliveryGaps - old.deliveryGaps,
                 gapsWithQueue4ms: gapsWithQueue4ms - old.gapsWithQueue4ms,
                 gapsWithFirstPacketGap: gapsWithFirstPacketGap - old.gapsWithFirstPacketGap,
                 targets: targets - old.targets, rtts: rtts - old.rtts, losses: losses - old.losses,
                 targetSum: targetSum - old.targetSum, rttSum: rttSum - old.rttSum, lossSum: lossSum - old.lossSum)
        }
    }

    private var priorFrame: (delivery: Double, firstPacket: Double)?

    private func observeReceiver(_ t: LDVideoTiming, at now: Double) {
        guard t.delivered else { return } // Stream headers share the callback.
        work.receiver.frames += 1
        if t.repaired { work.receiver.repairs += 1 }
        work.receiver.expiries += Int(t.expiries)
        work.receiver.skippedPackets += Int(t.skipped)
        if t.hasTarget { work.receiver.targets += 1; work.receiver.targetSum += Double(t.target) }
        if t.hasRTT { work.receiver.rtts += 1; work.receiver.rttSum += t.rtt }
        if t.hasLoss { work.receiver.losses += 1; work.receiver.lossSum += t.loss }
        guard t.matched else { priorFrame = nil; return }
        work.receiver.matched += 1
        if t.noParity { work.receiver.noParity += 1 }
        work.receiver.assemblyMS += Double(t.assemblyUS) / 1000
        work.receiver.queueMS += Double(t.queueUS) / 1000
        if t.queueUS >= 4000 { work.receiver.queueOver4ms += 1 }
        let first = now - Double(t.assemblyUS) / 1e6
        if let priorFrame {
            work.receiver.pairs += 1
            if now - priorFrame.delivery > 0.025 {
                work.receiver.deliveryGaps += 1
                if t.queueUS >= 4000 { work.receiver.gapsWithQueue4ms += 1 }
                if first - priorFrame.firstPacket > 0.025 { work.receiver.gapsWithFirstPacketGap += 1 }
            }
        }
        priorFrame = (now, first)
    }

    // Only synchronous video work on the shared receive thread can delay
    // the next PCM callback this way. VT completions run separately.
    struct ReceiveWork: Encodable {
        var callbacks = 0, over4ms = 0, overOneFrame = 0, admissionWaits = 0
        var callbackMS = 0.0, admissionWaitMS = 0.0
        var audioGapsHalfOccupied = 0
        var receiver = Receiver()

        func since(_ old: ReceiveWork) -> ReceiveWork {
            ReceiveWork(callbacks: callbacks - old.callbacks, over4ms: over4ms - old.over4ms,
                        overOneFrame: overOneFrame - old.overOneFrame,
                        admissionWaits: admissionWaits - old.admissionWaits,
                        callbackMS: callbackMS - old.callbackMS, admissionWaitMS: admissionWaitMS - old.admissionWaitMS,
                        audioGapsHalfOccupied: audioGapsHalfOccupied - old.audioGapsHalfOccupied,
                        receiver: receiver.since(old.receiver))
        }
    }
    private var work = ReceiveWork()
    private var videoSinceAudio = 0.0
    // Keep the subset of gaps and the denominator in the same section.
    struct ReceiveSnapshot {
        let work: ReceiveWork
        let audioGaps, paired, concealed, missed: Int
    }

    var receiveSnapshot: ReceiveSnapshot {
        lock.withLock {
            ReceiveSnapshot(work: work, audioGaps: audioGapsOver25ms, paired: pauses.paired,
                            concealed: concealments, missed: decoderMisses)
        }
    }

    func videoHandled(start: Double, end: Double, admissionWait: Double) {
        let elapsed = end - start
        guard elapsed.isFinite, elapsed >= 0 else { return }
        lock.withLock {
            work.callbacks += 1
            work.callbackMS += elapsed * 1_000
            if elapsed > 0.004 { work.over4ms += 1 }
            if elapsed > 1.0 / 60 { work.overOneFrame += 1 }
            if admissionWait.isFinite && admissionWait > 0 {
                work.admissionWaits += 1
                work.admissionWaitMS += admissionWait * 1_000
            }
            if let lastAudio { videoSinceAudio += max(0, end - max(start, lastAudio)) }
        }
    }

    // Compressed video delivered by the library, including parameter sets.
    // This excludes audio, FEC, protocol headers and missing payloads.
    func video(_ now: Double, bytes count: Int, lost: Int32, recovered: Bool, timing: LDVideoTiming = .init()) {
        lock.withLock {
            observeReceiver(timing, at: now)
            lastPacket = now
            pauses.observe(video: true, at: now)
            if intervalStart == nil { intervalStart = now }
            totalVideoBytes += count
            bytes += count
            lostFrames += max(0, Int(lost))
            if recovered { recoveredFrames += 1 }
        }
    }

    func videoFECFailure() { lock.withLock { fecFailures += 1 } }

    func videoTotals() -> (bytes: Int, lost: Int, recovered: Int, fecFailures: Int) {
        lock.withLock { (totalVideoBytes, lostFrames, recoveredFrames, fecFailures) }
    }

    func videoSample(_ now: Double) -> (mbps: Double?, lost: Int, recovered: Int) {
        lock.withLock {
            let duration = now - (intervalStart ?? now)
            guard duration >= 0.5 else { return (nil, lostFrames, recoveredFrames) }
            defer { intervalStart = now; bytes = 0 }
            return (Double(bytes) * 8e-6 / duration, lostFrames, recoveredFrames)
        }
    }
    var audioCallbacks: Int { lock.withLock { packets } }
    var audioArrivalGaps: Int { lock.withLock { audioGapsOver25ms } }

    func audioIssue(concealed: Bool, missing: Bool) {
        lock.withLock {
            if concealed { concealments += 1 }
            if missing { decoderMisses += 1 }
        }
    }

    var audioIssues: (concealments: Int, decoderMisses: Int) {
        lock.withLock { (concealments, decoderMisses) }
    }

    func audio(_ now: Double) {
        lock.withLock {
            if let prior = lastAudio, now - prior > 0.025 {
                audioGapsOver25ms += 1
                if videoSinceAudio >= (now - prior) / 2 { work.audioGapsHalfOccupied += 1 }
            }
            videoSinceAudio = 0
            pauses.observe(video: false, at: now)
            lastAudio = now
            lastPacket = now
            packets += 1
        }
    }

    func touch(_ now: Double) { lock.withLock { lastPacket = now } }
    func picture(_ now: Double) { lock.withLock { lastPicture = now } }
    func reset(_ now: Double) { lock.withLock { lastPacket = now; lastPicture = now; priorFrame = nil } }
    func stale(_ now: Double) -> Bool {
        lock.withLock { lastPacket.map { now - $0 >= 8 } ?? false }
    }
    func frozen(_ now: Double) -> Bool {
        lock.withLock { lastPicture.map { now - $0 >= 12 } ?? false }
    }
}

enum VideoVisibility {
    case waiting, restricted, visible
    static func resolve(online: Bool, replay: Bool, decoded: Bool, restricted: Bool) -> Self {
        if restricted { return .restricted }
        return decoded && (online || replay) ? .visible : .waiting
    }
}

/// Require presentation progress independently of incoming packets or decode.
/// A hidden window may legitimately stop receiving display callbacks.
struct DisplayHealth {
    private(set) var since = 0.0
    private var grace = 0.0

    mutating func reset(_ now: Double) {
        since = now
        grace = now
    }

    mutating func starved(_ now: Double, visible: Bool, last: Double?) -> Bool {
        if !visible { grace = now; return false }
        return now - max(grace, last ?? 0) >= 12
    }
}
