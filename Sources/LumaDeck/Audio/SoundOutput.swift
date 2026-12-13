import CAudio
import CoreAudio
import Foundation

/// configure/push are serialized by the transport. stop follows transport join.
/// Core Audio control may block, so only the dedicated queue opens devices.
/// The render callback stays entirely in C and never takes the Swift lock.
final class SoundOutput: @unchecked Sendable {
    private let control = DispatchQueue(label: "LumaDeck.audio.control", qos: .userInitiated)
    private let lock = NSLock()
    private var stream: Stream?
    private var priorUnderruns: UInt64 = 0
    private var priorDrops: UInt64 = 0
    private var priorRendered: UInt64 = 0
    private var unavailable = "waiting"

    var status: String {
        lock.withLock { stream?.status ?? unavailable }
    }

    var renderedFrames: UInt64 {
        lock.withLock { priorRendered + (stream.map { ld_audio_rendered($0.ring) } ?? 0) }
    }

    var queuedFrames: UInt32 {
        lock.withLock { stream.map { ld_audio_queued($0.ring) } ?? 0 }
    }

    var underruns: UInt64 {
        lock.withLock { priorUnderruns + (stream.map { ld_audio_underruns($0.ring) } ?? 0) }
    }

    var droppedFrames: UInt64 {
        lock.withLock { priorDrops + (stream.map { ld_audio_dropped($0.ring) } ?? 0) }
    }

    func configure(rate: UInt32, channels: UInt32) {
        // A rejected format also detaches the old ring. The next packet may
        // have a different channel count and must never reach the old reader.
        let next = Stream(rate: rate, channels: channels, queue: control)
        let old = exchange(next, absent: "unsupported format")
        control.async {
            old?.close()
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
        control.sync { old?.close() }
    }

    deinit { stop() }

    private func exchange(_ next: Stream?, absent: String) -> Stream? {
        lock.withLock {
            unavailable = absent
            let old = stream
            if let old {
                priorUnderruns += ld_audio_underruns(old.ring)
                priorDrops += ld_audio_dropped(old.ring)
                priorRendered += ld_audio_rendered(old.ring)
            }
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
                self.start()
            }
            if AudioObjectAddPropertyListenerBlock(system, &route, queue, callback) == noErr {
                listener = callback
            }
            start()
        }

        private func start(attempt: Int = 0) {
            guard !closed else { return }
            let status = ld_audio_start(ring)
            state.withLock {
                phase = status == noErr ? "running" : (attempt < 3 ? "retrying" : "unavailable")
            }
            guard status != noErr else { return }
            guard attempt < 3 else {
                NSLog("Audio output unavailable (Core Audio status %d)", status)
                return
            }
            queue.asyncAfter(deadline: .now() + .milliseconds(200 << attempt)) { [weak self] in
                self?.start(attempt: attempt + 1)
            }
        }

        func close() {
            closed = true
            if let listener {
                AudioObjectRemovePropertyListenerBlock(system, &route, queue, listener)
                self.listener = nil
            }
            ld_audio_stop(ring)
        }

        deinit { ld_audio_destroy(ring) }
    }
}
