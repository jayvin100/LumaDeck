import CAudio
import CoreAudio
import Foundation

// Both active and retiring rings remain counted until their output units
// have stopped. This owner is independent of SoundOutput so its final release
// on the control queue cannot invoke a synchronous stop on that same queue.
final class AudioAccounting: @unchecked Sendable {
    struct Totals {
        var accepted: UInt64 = 0, pulls: UInt64 = 0, depthSum: UInt64 = 0
        var gaps: UInt64 = 0, dropped: UInt64 = 0, rendered: UInt64 = 0
        var rejected: UInt64 = 0, padding: UInt64 = 0, clockJumps: UInt64 = 0

        mutating func add(_ ring: OpaquePointer) {
            accepted += ld_audio_accepted(ring)
            pulls += ld_audio_pulls(ring)
            depthSum += ld_audio_depth_sum(ring)
            gaps += ld_audio_underruns(ring)
            rendered += ld_audio_rendered(ring)
            let lost = ld_audio_rejected(ring)
            rejected += lost
            dropped += lost + ld_audio_trimmed(ring)
            padding += ld_audio_padding(ring)
            clockJumps += ld_audio_clock_jumps(ring)
        }
    }

    private let lock = NSLock()
    private var finished = Totals()
    private var open: Set<OpaquePointer> = []

    func attach(_ ring: OpaquePointer) {
        lock.withLock { _ = open.insert(ring) }
    }

    // Caller retains the ring until this method returns, after the last pull.
    func retire(_ ring: OpaquePointer) {
        lock.withLock {
            guard open.remove(ring) != nil else { return }
            finished.add(ring)
            // Queued PCM cannot play once this format has retired.
            finished.dropped += UInt64(ld_audio_queued(ring))
        }
    }

    var totals: Totals {
        lock.withLock {
            var all = finished
            for ring in open { all.add(ring) }
            return all
        }
    }
}

/// configure/push are serialized by the transport. stop follows transport join.
/// Core Audio control may block, so only the dedicated queue opens devices.
/// The render callback stays entirely in C and never takes the Swift lock.
final class SoundOutput: @unchecked Sendable {
    private let control = DispatchQueue(label: "LumaDeck.audio.control", qos: .userInitiated)
    private let lock = NSLock()
    private var stream: Stream?
    private let accounting = AudioAccounting()
    var totals: AudioAccounting.Totals { accounting.totals }
    private var unavailable = "waiting"

    var status: String {
        lock.withLock { stream?.status ?? unavailable }
    }

    var renderedFrames: UInt64 { totals.rendered }

    var queuedFrames: UInt32 {
        lock.withLock { stream.map { ld_audio_queued($0.ring) } ?? 0 }
    }

    var underruns: UInt64 { totals.gaps }
    var droppedFrames: UInt64 { totals.dropped }

    func configure(rate: UInt32, channels: UInt32) {
        // A rejected format also detaches the old ring. The next packet may
        // have a different channel count and must never reach the old reader.
        let next = Stream(rate: rate, channels: channels, queue: control)
        let old = exchange(next, absent: "unsupported format")
        control.async { [accounting] in
            old?.close(accounting)
            next?.open()
        }
    }

    func push(_ pcm: UnsafePointer<Int16>, frames: Int) {
        guard frames > 0, let count = UInt32(exactly: frames) else { return }
        if let stream = lock.withLock({ self.stream }) {
            ld_audio_push(stream.ring, pcm, count)
        }
    }

    func stop() {
        let old = exchange(nil, absent: "stopped")
        control.sync { old?.close(accounting) }
    }

    deinit { stop() }

    private func exchange(_ next: Stream?, absent: String) -> Stream? {
        lock.withLock {
            unavailable = absent
            let old = stream
            if let next { accounting.attach(next.ring) }
            stream = next
            return old
        }
    }

    // Only the opaque ring is shared. The listener and lifecycle are confined
    // to the control queue. Queued notifications cannot reopen a retired unit.
    private final class Stream: @unchecked Sendable {
        let ring: OpaquePointer
        private let queue: DispatchQueue
        private let system = AudioObjectID(kAudioObjectSystemObject)
        private var route = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain
        )
        private var listener: AudioObjectPropertyListenerBlock?
        private var closed = false
        private var startGeneration: UInt64 = 0
        private let state = NSLock()
        private var phase = "starting"
        var status: String {
            state.withLock { "\(phase) · \(ld_audio_rendered(ring)) frames" }
        }

        init?(rate: UInt32, channels: UInt32, queue: DispatchQueue) {
            guard let ring = ld_audio_create(rate, channels) else { return nil }
            self.ring = ring
            self.queue = queue
        }

        func open() {
            // DefaultOutput follows normal switches. Also reopen on a route
            // notification to recover after intervals without an output device.
            let callback: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                guard let self, !self.closed else { return }
                ld_audio_stop(self.ring)
                self.start(reopening: true)
            }
            if AudioObjectAddPropertyListenerBlock(system, &route, queue, callback) == noErr {
                listener = callback
            }
            start()
        }

        private func start(attempt: Int = 0, reopening: Bool = false) {
            guard !closed else { return }
            if attempt == 0 { startGeneration &+= 1 }
            let generation = startGeneration
            if reopening { ld_audio_discard_stopped(ring) }
            let status = ld_audio_start(ring)
            state.withLock {
                phase = status == noErr ? "running" : "retrying"
            }
            guard status != noErr else { return }
            // A device can take several seconds to become available and
            // need not generate a second default-output notification.
            let delay = 200 << min(attempt, 5)
            queue.asyncAfter(deadline: .now() + .milliseconds(delay)) { [weak self] in
                guard let self, !self.closed, self.startGeneration == generation else { return }
                self.start(attempt: min(attempt + 1, 5), reopening: true)
            }
        }

        func close(_ accounting: AudioAccounting) {
            closed = true
            if let listener {
                AudioObjectRemovePropertyListenerBlock(system, &route, queue, listener)
                self.listener = nil
            }
            ld_audio_stop(ring)
            accounting.retire(ring)
        }

        deinit { ld_audio_destroy(ring) }
    }
}
