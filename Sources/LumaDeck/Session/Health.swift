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
    var audioCallbacks: Int { lock.withLock { packets } }
    func audio(_ now: Double) { lock.withLock { lastPacket = now; packets += 1 } }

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
