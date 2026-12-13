/// Serial control-plane state for a single console. Deliver events and dispatch
/// the resulting effects in order on one executor. Media data bypasses this type.
struct SessionMachine {
    enum Event {
        /// An authorized launch or user request. Only this may wake the console.
        case connect
        /// Intentional disconnect, leaving the console on.
        case disconnect
        /// An explicit user quit (e.g. Cmd-Q), never a system termination.
        case quit
        case terminate, sleep, wake
        /// Forward the generation supplied to the corresponding effect.
        case retry(UInt64)
        case connected(UInt64)
        /// Latest actual presentation at a visible playback tick, nil on interruption.
        case playback(UInt64, lastPresented: Double?)
        /// Includes start failures. Report even if no worker was created.
        case lost(UInt64, retryable: Bool)
        /// Acknowledge .stop after releasing the attempt and joining its worker.
        case stopped(UInt64)
    }

    enum Effect: Equatable {
        case start(UInt64, allowWake: Bool)
        /// Request rest only if still connected, then stop, join and release.
        /// Always return .stopped, even after a failed start.
        case stop(UInt64, rest: Bool)
        /// Deliver .retry once after this delay. Stale timers are harmless.
        case schedule(UInt64, seconds: Double)
        case exit
    }

    private enum AfterStop: Equatable {
        case idle, retry, exit
    }

    private enum Phase: Equatable {
        case idle, starting, connected, retiring(AfterStop), waiting, finished
    }

    // Brief reconnects and repeated failures share one budget. Only a
    // sustained run of displayed video can restore it without a new connect.
    private var progress: (start: Double, last: Double)?
    private static let delays: [Double] = [1, 2, 4, 8, 12]
    private var retryCount = 0
    private var phase = Phase.idle
    private var sleeping = false
    private(set) var generation: UInt64 = 0

    var isConnected: Bool { phase == .connected }
    /// Includes waiting for a retry timer or a worker join.
    var isBusy: Bool { phase != .idle && phase != .finished }

    mutating func accept(_ event: Event) -> [Effect] {
        guard phase != .finished else { return [] }
        switch event {
        case .connect:
            guard phase == .idle, !sleeping else { return [] }
            retryCount = 0
            return start(allowWake: true)

        case .connected(let id):
            guard id == generation, phase == .starting else { return [] }
            phase = .connected

        case .playback(let id, let lastPresented):
            guard id == generation, phase == .connected, retryCount > 0 else { return [] }
            guard let time = lastPresented, time.isFinite, time > 0 else {
                progress = nil
                return []
            }
            // Sampled once a second. Do not count a long gap on the main
            // thread, a stalled display or a timestamp discontinuity as play.
            guard let prior = progress, time >= prior.last, time - prior.last <= 2 else {
                progress = (time, time)
                return []
            }
            if time - prior.start >= 600 {
                retryCount = 0
                progress = nil
            } else {
                progress = (prior.start, time)
            }

        case .lost(let id, let retryable):
            guard id == generation, phase == .starting || phase == .connected else { return [] }
            let retry = retryable && retryCount < Self.delays.count
            return retire(then: retry ? .retry : .idle)

        case .stopped(let id):
            guard id == generation, case .retiring(let next) = phase else { return [] }
            switch next {
            case .idle:
                phase = .idle
            case .exit:
                phase = .finished
                return [.exit]
            case .retry:
                phase = .waiting
                let delay = Self.delays[retryCount]
                retryCount += 1
                return [.schedule(id, seconds: delay)]
            }

        case .retry(let id):
            guard id == generation, phase == .waiting, !sleeping else { return [] }
            return start(allowWake: false)

        case .sleep:
            sleeping = true
            return retire(then: .idle)
        case .wake:
            // Never reconnect automatically after system sleep.
            sleeping = false
        case .disconnect:
            return retire(then: .idle)
        case .quit:
            return retire(then: .exit, rest: isConnected)
        case .terminate:
            return retire(then: .exit)
        }
        return []
    }

    private mutating func start(allowWake: Bool) -> [Effect] {
        generation += 1
        progress = nil
        phase = .starting
        return [.start(generation, allowWake: allowWake)]
    }

    private mutating func retire(then next: AfterStop, rest: Bool = false) -> [Effect] {
        switch phase {
        case .starting, .connected:
            phase = .retiring(next)
            return [.stop(generation, rest: rest)]
        case .retiring(let pending):
            // Exit is sticky. Disconnect and sleep can cancel a pending retry
            // while the transport finishes teardown, without a second stop.
            if pending != .exit { phase = .retiring(next) }
        case .idle, .waiting:
            if next == .exit {
                phase = .finished
                return [.exit]
            }
            phase = .idle
        case .finished:
            break
        }
        return []
    }
}
