import CTransport
import Foundation
import QuartzCore

/// A single attempt owns the borrowed callback context until the C worker has
/// joined. Never synchronously hop to the main thread from a transport callback.
final class Attempt: @unchecked Sendable {
    enum Notice {
        case online, pin, restricted(Bool), waking, lost(String, retry: Bool), rumble(UInt8, UInt8), triggers(TriggerEffects)
    }
    let id: UInt64
    let sound = SoundOutput()
    let health: MediaHealth
    let decoder: VideoDecoder
    private let validation: Bool
    private let send: @Sendable (Notice) -> Void
    private let queue = DispatchQueue(label: "LumaDeck.transport", qos: .userInitiated)
    private let cancellation = NSLock()
    private var retiring = false
    private var inputs = InputQueue() // protected by cancellation
    private var handle: OpaquePointer? // confined to queue

    init(id: UInt64, health: MediaHealth, decoder: VideoDecoder, validation: Bool = false, send: @escaping @Sendable (Notice) -> Void) {
        self.id = id
        self.validation = validation
        self.health = health
        self.decoder = decoder
        self.send = send
    }

    private static func owner(_ pointer: UnsafeMutableRawPointer?) -> Attempt {
        Unmanaged<Attempt>.fromOpaque(pointer!).takeUnretainedValue()
    }

    private var callbacks: LDCallbacks {
        var cb = LDCallbacks()
        cb.context = Unmanaged.passUnretained(self).toOpaque()
        cb.event = { ptr, status in
            let owner = Attempt.owner(ptr)
            switch status {
            case 1: owner.send(.online)
            case 2: owner.send(.lost("Connection interrupted.", retry: true))
            case 4: owner.send(.pin)
            case 5, 6: owner.send(.restricted(status == 5))
            default: owner.send(.lost("Remote Play ended or the console declined the session.", retry: false))
            }
        }
        cb.video = { ptr, bytes, count, lost, recovered, timing in
            guard let bytes, count > 0 else { return false }
            let now = CACurrentMediaTime()
            let owner = Attempt.owner(ptr)
            owner.health.video(now, bytes: count, lost: lost, recovered: recovered, timing: timing)
            var wait = 0.0
            let ok = owner.decoder.push(UnsafeRawBufferPointer(start: bytes, count: count), arrival: now,
                                        onAdmissionWait: { wait = $0 })
            owner.health.videoHandled(start: now, end: CACurrentMediaTime(), admissionWait: wait)
            return ok
        }
        cb.videoFECFailure = { ptr in Attempt.owner(ptr).health.videoFECFailure() }
        cb.audioFormat = { ptr, rate, channels in Attempt.owner(ptr).sound.configure(rate: rate, channels: channels) }
        cb.audio = { ptr, pcm, frames in
            if let pcm {
                let owner = Attempt.owner(ptr)
                owner.health.audio(CACurrentMediaTime())
                owner.sound.push(pcm, frames: frames)
            }
        }
        cb.audioIssue = { ptr, concealed, missing in
            Attempt.owner(ptr).health.audioIssue(concealed: concealed, missing: missing)
        }
        cb.rumble = { ptr, left, right in Attempt.owner(ptr).send(.rumble(left, right)) }
        cb.triggers = { ptr, effects in Attempt.owner(ptr).send(.triggers(TriggerEffects(effects))) }
        return cb
    }

    func start(_ registration: Registration, allowWake: Bool) {
        queue.async { [self] in
            guard registration.valid else {
                send(.lost("Pair your console again.", retry: false))
                return
            }
            probe(registration, allowWake: allowWake, wakeDeadline: nil)
        }
    }

    private func probe(_ registration: Registration, allowWake: Bool, wakeDeadline: Double?, misses: Int = 0) {
        guard !cancellation.withLock({ retiring }) else { return }
        let state = ld_probe(registration.host, Array(registration.mac))
        guard !cancellation.withLock({ retiring }) else { return }
        let now = CACurrentMediaTime()
        switch state {
        case 1:
            guard WakeCheck.mayStartSession(validation: validation, sentWake: wakeDeadline != nil) else {
                send(.lost("Console became active before our wake request. Check cancelled.", retry: false))
                return
            }
            handle = ld_start(registration.host, Array(registration.registrationKey),
                              Array(registration.sessionKey), callbacks)
            if handle == nil { send(.lost("Remote Play could not start.", retry: true)) }
            return
        case 2 where allowWake && wakeDeadline == nil:
            guard ld_wake(registration.host, Array(registration.registrationKey)) else {
                send(.lost("The wake request could not be sent.", retry: false))
                return
            }
            send(.waking)
        case 0 where allowWake && wakeDeadline == nil && misses < 6:
            queue.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.probe(registration, allowWake: true, wakeDeadline: nil, misses: misses + 1)
            }
            return
        case 0, 2:
            guard let deadline = wakeDeadline, deadline > now else {
                send(.lost(state == 2 ? "The console is in rest mode." : "Console unavailable. Check Local Network access and the console address.",
                           retry: state == 0))
                return
            }
        default:
            send(.lost("A different console answered. Check your pairing.", retry: false))
            return
        }
        queue.asyncAfter(deadline: .now() + 0.75) { [weak self] in
            self?.probe(registration, allowWake: allowWake, wakeDeadline: wakeDeadline ?? now + 30)
        }
    }

    func input(_ snapshot: LDInput) {
        cancellation.withLock {
            guard !retiring, inputs.enqueue(snapshot) else { return }
            // Order the drain before stop under the same lock. Transport calls
            // run outside it, so the controller never waits for ld_input.
            queue.async { [self] in
                while var value = cancellation.withLock({ inputs.take() }) {
                    if let handle { ld_input(handle, &value) }
                }
            }
        }
    }

    func login(_ pin: String) {
        queue.async { [weak self] in
            if let handle = self?.handle { ld_login(handle, pin) }
        }
    }

    func stop(rest: Bool, done: @escaping @Sendable () -> Void) {
        cancellation.withLock { retiring = true }
        queue.async { [self] in
            if let handle { ld_stop(handle, rest) }
            handle = nil
            sound.stop()
            decoder.finish()
            done()
        }
    }
}
