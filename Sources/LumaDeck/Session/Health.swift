import Foundation

final class PairCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    func cancel() { lock.withLock { stopped = true } }
    var cancelled: Bool { lock.withLock { stopped } }
}

/// One instance per attempt so callbacks from old decoders cannot extend life.
final class MediaHealth: @unchecked Sendable {
    private let lock = NSLock()
    private var lastPacket: Double?
    private var lastPicture: Double?
    private var packets = 0
    private var lastAudio: Double?
    private var audioGapsOver25ms = 0
    private var totalVideoBytes = 0
    private var bytes = 0
    private var intervalStart: Double?
    private var lostFrames = 0, recoveredFrames = 0

    // Compressed video delivered by the library, including parameter sets.
    // This excludes audio, FEC, protocol headers and missing payloads.
    func video(_ now: Double, bytes count: Int, lost: Int32, recovered: Bool) {
        lock.withLock {
            lastPacket = now
            if intervalStart == nil { intervalStart = now }
            totalVideoBytes += count
            bytes += count
            lostFrames += max(0, Int(lost))
            if recovered { recoveredFrames += 1 }
        }
    }

    func videoTotals() -> (bytes: Int, lost: Int, recovered: Int) {
        lock.withLock { (totalVideoBytes, lostFrames, recoveredFrames) }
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

    func audio(_ now: Double) {
        lock.withLock {
            if let prior = lastAudio, now - prior > 0.025 { audioGapsOver25ms += 1 }
            lastAudio = now
            lastPacket = now
            packets += 1
        }
    }

    func touch(_ now: Double) { lock.withLock { lastPacket = now } }
    func picture(_ now: Double) { lock.withLock { lastPicture = now } }
    func reset(_ now: Double) { lock.withLock { lastPacket = now; lastPicture = now } }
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
