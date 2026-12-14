import Foundation
import QuartzCore

/// All mutable state lives under one lock. No frames, individual timestamps,
/// configuration values or identifiers are written to disk here.
final class Telemetry: @unchecked Sendable {
    struct Counts: Encodable {
        var received = 0, decoded = 0, replaced = 0, rejected = 0, cancelled = 0
        var submitted = 0, completed = 0, presented = 0, skipped = 0, failed = 0, reused = 0
        var withinOnePeriod = 0, within25ms = 0, withinTwoPeriods = 0
        var gpuTimeUnavailable = 0, outOfOrderPresentation = 0, gapsOver25ms = 0
        var inputGapsOver25ms = 0, inputPairsUnder8ms = 0, replacedAfterWait = 0
        // Only successive displayed pictures with consecutive source IDs
        // contribute. Keep just the previous pair in the in-memory session.
        var adjacentPairs = 0, adjacentInputGaps = 0, adjacentDisplayGaps = 0, adjacentBothGaps = 0
        var regularInputPairs = 0, displayGapsWithRegularInput = 0
        var settled: Bool {
            failed == 0 && rejected == 0 && received > 0 && received == decoded &&
            decoded == submitted + replaced + cancelled && submitted == completed && submitted == presented + skipped
        }
    }

    // Automatic recording only. Two seconds per bin, followed by a tail
    // for a delayed main-thread tick. No per-frame data leaves the process.
    struct Slice: Encodable {
        var presented = 0, matched = 0, within25ms = 0
        var postGPUSumMS = 0.0, matchedLatencySumMS = 0.0
        var regularInputs = 0, over26msAfterRegularInput = 0
        var grid = Grid120Hz()
        var display = DisplaySamples()
    }

    struct LaunchContext: Encodable {
        var pairingRead: String?
        var pinRequests = 0
        var stream: StreamRequest?

        mutating func recordRead(seconds: Double) {
            pairingRead = seconds < 0.05 ? "under50ms" : seconds < 0.5 ? "50to500ms" : "over500ms"
        }
    }

    private struct Summary: Encodable {
        let version = 2
        let generation: UInt64
        let quality, thermal, memoryPressure: String
        let elapsedSeconds: Double
        let counts: Counts
        let gpuMS, arrivalToPresentationMS, presentationIntervalMS: Timing.Summary
        let gpuMSByQuality: [String: Timing.Summary]
        let presentedPerReceived: Double?
    }

    /// Presentation and GPU completion can arrive in either order. A slot
    /// collision only discards an old sample. It must never join two frames.
    private struct Stages {
        private struct Slot {
            var source: UInt64?, gpuEnd = 0.0, display = 0.0
        }
        private var slots = Array(repeating: Slot(), count: 16)
        var waits = Timing(), replacementWaits = Timing(), postGPU = Timing()
        var displayGrid120Hz = Grid120Hz(), postGPUGrid120Hz = Grid120Hz()

        var slices: [Slice]?
        var launch: LaunchContext?

        static func index(_ elapsed: Double) -> Int {
            guard elapsed >= 0, elapsed < Telemetry.trialDuration else { return 30 }
            return Int(elapsed / 2)
        }

        mutating func record(_ event: FrameEvent, sequence: UInt64, arrival: Double, start: Double) {
            let i = Int(sequence % UInt64(slots.count))
            switch event {
            case .replacedAfterWait(let wait):
                replacementWaits.add(wait)
                return
            case .completed(_, let wait, let end):
                // A handed-off drawable requires no second acquisition.
                waits.add(wait, includeZero: true)
                guard end > 0 && end.isFinite else { return }
                if slots[i].source != sequence { slots[i] = Slot(source: sequence) }
                slots[i].gpuEnd = end
            case .presented(let time):
                guard time > 0 && time.isFinite else { return }
                if slots[i].source != sequence { slots[i] = Slot(source: sequence) }
                slots[i].display = time
            default: return
            }
            if slots[i].gpuEnd > 0 && slots[i].display > 0 {
                let ms = (slots[i].display - slots[i].gpuEnd) * 1_000
                postGPU.add(ms)
                postGPUGrid120Hz.add(ms)
                if slices != nil, ms > 0, ms < 86_400_000, slots[i].gpuEnd >= arrival {
                    let j = Self.index(arrival - start)
                    slices?[j].matched += 1
                    slices?[j].postGPUSumMS += ms
                    slices?[j].matchedLatencySumMS += (slots[i].display - arrival) * 1_000
                }
                slots[i] = Slot()
            }
        }
    }

    private struct Session {
        let generation: UInt64
        let requested: Quality
        let start: Double
        var counts = Counts()
        var stages: Stages?
        var gpu = Timing(), latency = Timing(), cadence = Timing()
        var lastPresented = 0.0, lastArrival = 0.0
        var lastSource: UInt64?
        // The previous section can still receive presentations. Delay just
        // the boundary interval, never the new picture's timing or counts.
        private var first: (source: UInt64, arrival: Double, time: Double)?
        var priorInput = 0.0, inputIntervals = Timing(), decodeDelay = Timing()

        init(generation: UInt64, quality: Quality, now: Double) {
            self.generation = generation
            requested = quality
            start = now
        }

        mutating func joinBoundary(after previous: Session) {
            if let first {
                guard first.time > previous.lastPresented else {
                    counts.outOfOrderPresentation += 1
                    return
                }
                recordInterval(from: previous.lastSource, arrival: previous.lastArrival,
                               time: previous.lastPresented, to: first.source,
                               arrival: first.arrival, time: first.time)
            } else {
                // No new picture yet. The next presentation uses this anchor.
                lastSource = previous.lastSource
                lastArrival = previous.lastArrival
                lastPresented = previous.lastPresented
            }
        }

        private mutating func recordInterval(from lastSource: UInt64?, arrival lastArrival: Double,
                                             time lastPresented: Double, to sequence: UInt64,
                                             arrival: Double, time: Double) {
            if lastPresented > 0 {
                let interval = time - lastPresented
                cadence.add(interval * 1_000)
                stages?.displayGrid120Hz.add(interval * 1_000)
                stages?.slices?[Stages.index(arrival - start)].grid.add(interval * 1_000)
                if interval > 0.025 { counts.gapsOver25ms += 1 }
                let input = arrival - lastArrival
                if let lastSource, sequence > lastSource, sequence - lastSource == 1,
                   input > 0, lastArrival > 0, arrival <= time, lastArrival <= lastPresented {
                    counts.adjacentPairs += 1
                    if input > 0.025 { counts.adjacentInputGaps += 1 }
                    if interval > 0.025 {
                        counts.adjacentDisplayGaps += 1
                        if input > 0.025 { counts.adjacentBothGaps += 1 }
                    }
                    if (0.012...0.021).contains(input) {
                        counts.regularInputPairs += 1
                        let j = Stages.index(arrival - start)
                        stages?.slices?[j].regularInputs += 1
                        if interval > 0.026 { stages?.slices?[j].over26msAfterRegularInput += 1 }
                        if interval > 0.025 { counts.displayGapsWithRegularInput += 1 }
                    }
                }
            }
        }

        mutating func observe(_ event: FrameEvent, sequence: UInt64, arrival: Double) {
            if stages != nil {
                stages?.record(event, sequence: sequence, arrival: arrival, start: start)
                if case .decoded = event { decodeDelay.add((CACurrentMediaTime() - arrival) * 1000) }
            }
            switch event {
            case .received:
                counts.received += 1
                if priorInput > 0 {
                    let delta = arrival - priorInput
                    inputIntervals.add(delta * 1_000)
                    if delta > 0.025 { counts.inputGapsOver25ms += 1 }
                    if delta >= 0 && delta < 0.008 { counts.inputPairsUnder8ms += 1 }
                }
                priorInput = arrival
            case .decoded: counts.decoded += 1
            case .rejected: counts.rejected += 1
            case .cancelled: counts.cancelled += 1
            case .reused: counts.reused += 1
            case .replaced: counts.replaced += 1
            case .replacedAfterWait:
                counts.replaced += 1
                counts.replacedAfterWait += 1
            case .submitted:
                counts.submitted += 1
            case .completed(let ms, _, _):
                counts.completed += 1
                guard ms.isFinite, ms > 0, ms < 86_400_000 else {
                    counts.gpuTimeUnavailable += 1
                    return
                }
                gpu.add(ms)
            case .skipped:
                counts.skipped += 1
            case .failed:
                counts.failed += 1
            case .presented(let time):
                guard time.isFinite, time > 0 else {
                    counts.skipped += 1
                    return
                }
                counts.presented += 1
                if arrival > 0, time >= arrival {
                    let delay = time - arrival
                    latency.add(delay * 1_000)
                    let j = Stages.index(arrival - start)
                    stages?.slices?[j].presented += 1
                    if delay <= 0.025 { stages?.slices?[j].within25ms += 1 }
                    if delay <= 1.0 / 60 { counts.withinOnePeriod += 1 }
                    if delay <= 0.025 { counts.within25ms += 1 }
                    if delay <= 2.0 / 60 { counts.withinTwoPeriods += 1 }
                }
                guard time > lastPresented else {
                    counts.outOfOrderPresentation += 1
                    lastSource = nil
                    return
                }
                if counts.presented == 1 {
                    first = (sequence, arrival, time)
                }
                recordInterval(from: lastSource, arrival: lastArrival, time: lastPresented,
                               to: sequence, arrival: arrival, time: time)
                lastSource = sequence
                lastPresented = time
                lastArrival = arrival
            }
        }
    }

    // Attribute delayed completion and presentation by original input time.
    // The ordinary diagnostics and watchdog continue uninterrupted.
    struct Window: Encodable {
        let slices: [Slice]?
        let launch: LaunchContext?
        let counts: Counts
        let displayGrid120Hz, postGPUGrid120Hz: Grid120Hz
        let drawableWaitMS, replacedDrawableWaitMS, gpuEndToDisplayMS: Timing.Summary
        let gpuMS, arrivalToPresentationMS, presentationIntervalMS, inputIntervalMS, arrivalToDecodedMS: Timing.Summary
    }

    static let trialDuration = 60.0
    private var trial: Session?
    private var recording: Session?
    private var previous: Session?
    private var stopBoundary: Double?

    private func section(at now: Double) -> Session {
        var part = Session(generation: session.generation, quality: session.requested, now: now)
        part.stages = Stages()
        return part
    }

    private static func snapshot(_ t: Session) -> Window {
        let stages = t.stages!
        return Window(slices: stages.slices, launch: stages.launch,
                      counts: t.counts, displayGrid120Hz: stages.displayGrid120Hz,
                      postGPUGrid120Hz: stages.postGPUGrid120Hz, drawableWaitMS: stages.waits.summary,
                      replacedDrawableWaitMS: stages.replacementWaits.summary,
                      gpuEndToDisplayMS: stages.postGPU.summary, gpuMS: t.gpu.summary,
                      arrivalToPresentationMS: t.latency.summary, presentationIntervalMS: t.cadence.summary,
                      inputIntervalMS: t.inputIntervals.summary, arrivalToDecodedMS: t.decodeDelay.summary)
    }

    // The current section starts immediately, even while callbacks for the
    // preceding minute are draining. The lock is shared with frame admission.
    func openSection(launch: LaunchContext? = nil, clock: () -> Double = CACurrentMediaTime) -> Double {
        lock.withLock {
            precondition(previous == nil && stopBoundary == nil)
            let boundary = clock()
            previous = recording
            recording = section(at: boundary)
            recording?.stages?.slices = Array(repeating: Slice(), count: 31)
            recording?.stages?.launch = launch
            if let previous {
                recording?.priorInput = previous.priorInput
            }
            return boundary
        }
    }

    func sampleDisplay(_ sample: DisplaySample, at now: Double) {
        lock.withLock {
            guard let start = recording?.start, now >= start, stopBoundary == nil else { return }
            recording?.stages?.slices?[Stages.index(now - start)].display.add(sample)
        }
    }

    func drainSection(force: Bool) -> Window? {
        let closed: Session? = lock.withLock {
            // Input is serialized. Until the first newer source is admitted,
            // an older one can still be between timestamping and .received.
            guard let pending = previous, force ||
                (pending.counts.settled && (recording?.counts.received ?? 0) > 0) else { return nil }
            recording?.joinBoundary(after: pending)
            previous = nil
            return pending
        }
        return closed.map(Self.snapshot)
    }

    func freezeRecording(clock: () -> Double = CACurrentMediaTime) -> Double {
        lock.withLock {
            let now = clock()
            stopBoundary = now
            return now
        }
    }

    // Called after transport join and decoder drain. Presentation callbacks
    // for earlier sources may still be in flight on the render worker.
    var recordingSettled: Bool {
        lock.withLock {
            func done(_ part: Session?) -> Bool {
                guard let c = part?.counts else { return true }
                return c.received == 0 || c.settled
            }
            return done(previous) && done(recording)
        }
    }

    func closeSection() -> Window? {
        let closed: Session? = lock.withLock {
            defer { recording = nil; stopBoundary = nil }
            return recording
        }
        return closed.map(Self.snapshot)
    }

    @discardableResult
    func beginTrial(clock: () -> Double = CACurrentMediaTime) -> Double {
        lock.withLock {
            let start = clock()
            trial = section(at: start)
            return start
        }
    }

    func finishTrial(requireSettled: Bool = false) -> Window? {
        let closed: Session? = lock.withLock {
            guard let t = trial else { return nil }
            if requireSettled && !t.counts.settled { return nil }
            trial = nil
            return t
        }
        return closed.map(Self.snapshot)
    }

    private let lock = NSLock()
    private var earliestArrival = 0.0
    private var session = Session(generation: 0, quality: .playback, now: CACurrentMediaTime())
    private var memory: DispatchSource.MemoryPressureEvent = .normal
    private let pressure = DispatchSource.makeMemoryPressureSource(
        eventMask: [.normal, .warning, .critical], queue: .global(qos: .utility))

    init() {
        pressure.setEventHandler { [weak self] in
            guard let self else { return }
            let event = self.pressure.data
            self.lock.withLock { self.memory = event }
        }
        pressure.activate()
    }

    deinit { pressure.cancel() }

    func reset(generation: UInt64, quality: Quality, rejectEarlier: Bool = false) {
        lock.withLock {
            let now = CACurrentMediaTime()
            trial = nil
            previous = nil
            recording = nil
            stopBoundary = nil
            earliestArrival = rejectEarlier ? now : 0
            session = Session(generation: generation, quality: quality, now: now)
        }
    }

    func record(_ event: FrameEvent, sequence: UInt64, arrival: Double, generation: UInt64) {
        lock.withLock {
            guard session.generation == generation, arrival >= earliestArrival else { return }
            session.observe(event, sequence: sequence, arrival: arrival)
            if let start = trial?.start, arrival >= start, arrival < start + Self.trialDuration {
                trial?.observe(event, sequence: sequence, arrival: arrival)
            }
            guard let boundary = recording?.start, arrival < (stopBoundary ?? .infinity) else { return }
            if arrival >= boundary {
                recording?.observe(event, sequence: sequence, arrival: arrival)
            } else if let start = previous?.start, arrival >= start {
                previous?.observe(event, sequence: sequence, arrival: arrival)
                if case .received = event, recording?.counts.received == 0 {
                    recording?.priorInput = previous!.priorInput
                }
            }
        }
    }

    private func summary() -> Summary {
        let thermal: String
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: thermal = "nominal"
        case .fair: thermal = "fair"
        case .serious: thermal = "serious"
        case .critical: thermal = "critical"
        @unknown default: thermal = "unknown"
        }
        return lock.withLock {
            let c = session.counts, gpu = session.gpu.summary
            let pressure = memory.contains(.critical) ? "critical" : memory.contains(.warning) ? "warning" : "normal"
            return Summary(generation: session.generation, quality: session.requested.rawValue,
                           thermal: thermal, memoryPressure: pressure, elapsedSeconds: CACurrentMediaTime() - session.start,
                           counts: c, gpuMS: gpu, arrivalToPresentationMS: session.latency.summary,
                           presentationIntervalMS: session.cadence.summary, gpuMSByQuality: [session.requested.rawValue: gpu],
                           presentedPerReceived: c.received > 0 ? Double(c.presented) / Double(c.received) : nil)
        }
    }

    func lastPresentation(generation: UInt64, since: Double) -> Double? {
        lock.withLock {
            guard session.generation == generation, session.lastPresented > 0,
                  session.lastArrival >= since else { return nil }
            return session.lastPresented
        }
    }

    func deliveryCounts() -> String {
        lock.withLock {
            let c = session.counts
            return "Received \(c.received), decoded \(c.decoded), presented \(c.presented), failed \(c.failed)"
        }
    }

    func snapshot() -> String {
        let s = summary(), c = s.counts
        func ms(_ x: Double?) -> String { x.map { String(format: "%.2f", $0) } ?? "—" }
        return """
        Thermal \(s.thermal) · memory \(s.memoryPressure)
        Received \(c.received) · decoded \(c.decoded) · presented \(c.presented)
        Replaced \(c.replaced) · skipped \(c.skipped) · errors \(c.failed)
        GPU p95 \(ms(s.gpuMS.p95)) ms · arrival to display p50 \(ms(s.arrivalToPresentationMS.p50)) ms
        """
    }

    func report() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(summary()) else { return #"{"error":"metrics encoding failed"}"# }
        return String(decoding: data, as: UTF8.self)
    }
}
