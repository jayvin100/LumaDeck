import CTransport
import Foundation
import QuartzCore

/// A single attempt owns the borrowed callback context until the C worker has
/// joined. Never synchronously hop to the main thread from a transport callback.
final class Attempt: @unchecked Sendable {
    /// All connection decisions use this one set of operations. Offline tests
    /// can exercise Connect and stop without any sockets or Keychain access.
    struct Network {
        let locate: (Registration) -> LDRoute
        let probe: (Registration, LDRoute) -> Int32
        let router: (Registration, () -> Bool) throws -> LDRoute?
        let close: (LDRoute) -> Void
        let wake: (Registration, LDRoute) -> Bool
        let start: (Registration, LDRoute, UInt32, LDCallbacks) -> OpaquePointer?
        let stop: (OpaquePointer, Bool) -> Bool
        /// The physical interface on the console's own subnet, when the
        /// system would route the console elsewhere. Zero otherwise.
        var link: (Registration) -> LDRoute = { _ in LDRoute() }

        static let native = Network(
            locate: { ld_route($0.host) },
            probe: { ld_probe($0.host, Array($0.mac), $1) },
            router: { try Away.open(for: $0, cancelled: $1) },
            close: { ld_away_close($0) },
            wake: { ld_wake($0.host, Array($0.registrationKey), $1) },
            start: { ld_start($0.host, Array($0.registrationKey), Array($0.sessionKey), $1, $2, $3) },
            stop: { ld_stop($0, $1) },
            link: { ld_route_link($0.host) })
    }

    enum Notice {
        case online, pin, restricted(Bool), waking, tryingAway, request(StreamRequest)
        case lost(String, retry: Bool, signIn: SignIn? = nil)
        case rumble(UInt8, UInt8), triggers(TriggerEffects)
    }

    enum SignIn: Sendable {
        case firstUse, renew

        var message: String {
            switch self {
            case .firstUse: return "Can’t find your PS5 nearby. Sign in to PSN to play away from home."
            case .renew: return "Sign in to PSN again to play away from home."
            }
        }

        // Preserve home retries while the Mac is still joining a network.
        // Any other full miss may be away, including Wi-Fi that reuses the
        // home address range or routes through a VPN.
        static func eligible(route: LDRoute, state: Int32, allowWake: Bool,
                             sentWake: Bool, validation: Bool) -> Bool {
            route.index != 0 && route.away == 0 &&
                PSNConnection.eligible(state: state, allowWake: allowWake, sentWake: sentWake, validation: validation)
        }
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
    private var route = LDRoute()
    private var awayFailure: String?
    private var retryLocal = true
    private let psnAccount: PSNAccount?
    private let network: Network
    private let psn: PSNConnection
    private var psnFailure: PSNProblem?
    private var psnStarted = false // protected by cancellation
    private var signIn: SignIn?
    private var metered: @Sendable () -> Bool = { false }
    private var retryLimit: UInt32 = 20_000
    private var handle: OpaquePointer? // confined to queue

    init(id: UInt64, health: MediaHealth, decoder: VideoDecoder, validation: Bool = false,
         psnAccount: PSNAccount? = nil, network: Network = .native, psn: PSNConnection = PSNConnection(),
         send: @escaping @Sendable (Notice) -> Void) {
        self.id = id
        self.validation = validation
        self.psnAccount = validation ? nil : psnAccount
        self.network = network
        self.psn = psn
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
            case 7:
                owner.psn.report("PSN session ended: a different console answered.")
                owner.send(.lost(PSNProblem.wrongConsole.message, retry: false))
            default:
                if owner.cancellation.withLock({ owner.psnStarted && !owner.retiring }) {
                    owner.psn.report("PSN session ended.")
                }
                owner.send(.lost("Remote Play ended or the console declined the session.", retry: false))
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

    func start(_ registration: Registration, allowWake: Bool, metered: @escaping @Sendable () -> Bool, retryLimit: UInt32) {
        queue.async { [self] in
            guard registration.valid else {
                send(.lost("Pair your console again.", retry: false))
                return
            }
            self.metered = metered
            self.retryLimit = retryLimit
            probe(registration, allowWake: allowWake, wakeDeadline: nil)
        }
    }

    private func probe(_ registration: Registration, allowWake: Bool, wakeDeadline: Double?, misses: Int = 0) {
        guard !cancellation.withLock({ retiring }) else { return }
        // A Wi-Fi route can appear during startup. Keep the chosen path
        // fixed after a wake or an authenticated tunnel selection.
        var state: Int32
        if wakeDeadline == nil && route.away == 0 && (!validation || misses == 0) {
            (state, route) = locateAndProbe(registration)
        } else {
            state = network.probe(registration, route)
        }
        guard !cancellation.withLock({ retiring }) else { return }
        switch SearchStep.next(state: state, misses: misses, route: route, sentWake: wakeDeadline != nil,
                               validation: validation, allowWake: allowWake, triedAway: awayFailure != nil) {
        case .probeAgain:
            queue.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                self?.probe(registration, allowWake: allowWake, wakeDeadline: nil, misses: misses + 1)
            }
            return
        case .openAway:
            send(.tryingAway)
            if let psnAccount,
               PSNConnection.eligible(state: state, allowWake: allowWake,
                                      sentWake: wakeDeadline != nil, validation: validation),
               psn.resolve(psnAccount, for: registration, on: queue, completion: { [weak self] result in
                   self?.afterLookup(result, registration: registration, allowWake: allowWake, misses: misses)
               }) { return }
            do {
                if let remote = try network.router(registration, { self.cancellation.withLock { self.retiring } }) {
                    route = remote
                    guard !cancellation.withLock({ retiring }) else { return }
                    // Wi-Fi can recover while the router authenticates. Keep
                    // home quality when a fresh on-link probe matches.
                    let local = network.locate(registration)
                    let reply = local.direct && state == 0 ? network.probe(registration, local) : 0
                    guard !cancellation.withLock({ retiring }) else { return }
                    if reply == 1 || reply == 2 {
                        network.close(remote)
                        route = local
                        state = reply
                    } else {
                        probe(registration, allowWake: allowWake, wakeDeadline: nil)
                        return
                    }
                } else {
                    if route.direct || route.index == 0 {
                        awayFailure = "No local PS5 reply. Check Local Network access and PS5 power."
                    } else {
                        awayFailure = psnAccount == nil
                            ? "No local PS5 reply. This launch can’t sign in to PSN for away play."
                            : "No local PS5 reply. Check Local Network access or sign in to PSN in Away from Home."
                    }
                }
            } catch is CancellationError {
                return
            } catch Away.Problem.noHandshake {
                awayFailure = "No authenticated reply from your home router. Check the network and WireGuard connection."
            } catch Away.Problem.anotherConsole {
                retryLocal = false
                awayFailure = "Away from Home belongs to another PS5. Import a new connection."
            } catch Away.Problem.unreadable {
                retryLocal = false
                awayFailure = "Unlock Keychain to access Away from Home."
            } catch {
                awayFailure = "Couldn’t open the home connection. Check your internet connection and router settings."
            }
            // Resume the rest of the local budget, without a second Keychain
            // read. A mismatch is terminal and can never authorize a wake.
            guard !cancellation.withLock({ retiring }) else { return }
        case .continueLocally: break
        }
        applyProbe(state, registration, allowWake: allowWake, wakeDeadline: wakeDeadline, misses: misses)
    }

    /// A system VPN can claim the console's home address while the Mac is
    /// at home. Ask the physical interface first. Only a matching console
    /// selects it. Otherwise use the route the system would choose.
    private func locateAndProbe(_ registration: Registration) -> (Int32, LDRoute) {
        let link = network.link(registration)
        if link.index != 0 {
            let reply = network.probe(registration, link)
            if reply == 1 || reply == 2 { return (reply, link) }
            guard !cancellation.withLock({ retiring }) else { return (0, LDRoute()) }
        }
        let chosen = network.locate(registration)
        return (network.probe(registration, chosen), chosen)
    }

    private func applyProbe(_ state: Int32, _ registration: Registration, allowWake: Bool,
                            wakeDeadline: Double?, misses: Int) {
        guard !cancellation.withLock({ retiring }) else { return }
        let now = CACurrentMediaTime()
        switch state {
        case 1:
            guard WakeCheck.mayStartSession(validation: validation, sentWake: wakeDeadline != nil) else {
                send(.lost("Console became active before our wake request. Check cancelled.", retry: false))
                return
            }
            let request = StreamRequest(route: route, metered: metered(), retryLimit: retryLimit)
            send(.request(request))
            handle = network.start(registration, route, request.kbps, callbacks)
            if handle == nil { send(.lost("Remote Play could not start.", retry: true)) }
            return
        case 2 where allowWake && wakeDeadline == nil:
            guard network.wake(registration, route) else {
                send(.lost("The wake request could not be sent.", retry: false))
                return
            }
            send(.waking)
        case 0 where SearchStep.retryMiss(misses: misses, allowWake: allowWake, route: route, sentWake: wakeDeadline != nil):
            queue.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.probe(registration, allowWake: allowWake, wakeDeadline: nil, misses: misses + 1)
            }
            return
        case 0, 2:
            guard let deadline = wakeDeadline, deadline > now else {
                let hint = route.away == 0 ? (awayFailure ?? "Console unavailable. Check Local Network access.") :
                    "WireGuard connected, but the PS5 didn’t reply. Check home network access and PS5 power."
                let failure = SearchStep.failure(psn: psnFailure, fallback: hint,
                                                 retry: route.away == 0 ? retryLocal : !allowWake)
                let mayOffer = retryLocal && SignIn.eligible(route: route, state: state, allowWake: allowWake,
                                                            sentWake: wakeDeadline != nil, validation: validation)
                send(.lost(state == 2 ? "The console is in rest mode." : failure.message,
                           retry: state == 0 && failure.retry, signIn: mayOffer ? signIn : nil))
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

    // Always called on the serial transport queue. A fresh local response
    // takes priority even if it arrived while PSN prepared its control offer.
    private func afterLookup(_ result: Result<PSNAccess?, Error>, registration: Registration,
                             allowWake: Bool, misses: Int) {
        guard !cancellation.withLock({ retiring }) else { return }
        switch result {
        case .success(let ticket?):
            let request = StreamRequest(path: .psn, metered: metered(), retryLimit: retryLimit)
            // A session worker can end before start returns.
            cancellation.withLock { psnStarted = true }
            let outcome = psn.start(ticket, for: registration, kbps: request.kbps, callbacks: callbacks,
                                    recheck: { [self] in
                guard !cancellation.withLock({ retiring }) else { return (-1, LDRoute()) }
                return locateAndProbe(registration)
            }, requesting: { [self] in send(.request(request)) })
            if case .started = outcome {} else { cancellation.withLock { psnStarted = false } }
            switch outcome {
            case .started(let stream):
                handle = stream
                return
            case .cancelled: return
            case .failed(requested: true):
                psn.report("PSN setup failed after the console request.")
                // The console may have seen the request even on timeout.
                // Never try a second wake-capable route in this attempt.
                send(.lost("PSN couldn’t establish Remote Play. Check the console before trying again.", retry: false))
                return
            case .failed(requested: false):
                psn.report("PSN setup failed before the console request.")
                psnFailure = .setupFailed
            case let .local(state, direct):
                route = direct
                applyProbe(state, registration, allowWake: allowWake, wakeDeadline: nil, misses: misses)
                return
            }
        case .failure(is CancellationError): psnFailure = .cancelled
        case .failure(let error):
            let problem = error as? PSNProblem ?? .unavailable
            psn.report("PSN sign-in check failed: \(problem).")
            psnFailure = problem
            if problem == .signInAgain || problem == .accessExpired || problem == .client { signIn = .renew }
        case .success(nil): signIn = .firstUse
        }
        // Lookup is one-shot. Resume the ordinary home and router path.
        probe(registration, allowWake: allowWake, wakeDeadline: nil, misses: misses)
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
        psn.cancel(on: queue) { [self] in
            let mismatch = handle.map { network.stop($0, rest) } ?? false
            handle = nil
            network.close(route)
            route = LDRoute()
            sound.stop()
            decoder.finish()
            psn.joined(mismatch: mismatch, account: psnAccount, done: done)
        }
    }
}
