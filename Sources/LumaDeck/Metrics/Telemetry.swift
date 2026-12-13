import Foundation
import QuartzCore

/// All mutable state lives under one lock. No frames, individual timestamps,
/// configuration values or identifiers are written to disk here.
final class Telemetry: @unchecked Sendable {
    private struct Counts: Encodable {
        var received = 0, decoded = 0, replaced = 0, rejected = 0
        var submitted = 0, completed = 0, presented = 0, skipped = 0, failed = 0, reused = 0
        var gpuTimeUnavailable = 0, outOfOrderPresentation = 0, gapsOver25ms = 0
    }

    private struct Summary: Encodable {
        let version = 1
        let generation: UInt64
        let quality, effectiveQuality, thermal, memoryPressure: String
        let transitions: Int
        let lastTransition: String
        let elapsedSeconds: Double
        let counts: Counts
        let gpuMS, arrivalToPresentationMS, presentationIntervalMS: Timing.Summary
        let gpuMSByQuality: [String: Timing.Summary]
        let presentedPerReceived: Double?
    }

    private struct Submission {
        let sequence: UInt64
        let mode: Quality
        let epoch: Int
    }

    private struct Session {
        let generation: UInt64
        let requested: Quality
        let start: Double
        var controller: QualityController
        var counts = Counts()
        var gpu = Timing(), latency = Timing(), cadence = Timing()
        var gpuByMode: [Quality: Timing] = [:]
        var lastPresented = 0.0, lastArrival = 0.0
        // A bounded tag table lets late GPU callbacks retain their original
        // quality across adaptive switches. Unknown tags remain unattributed.
        var tags = [Submission?](repeating: nil, count: 128)

        init(generation: UInt64, quality: Quality, now: Double) {
            self.generation = generation
            requested = quality
            start = now
            controller = QualityController(quality, now: now)
        }

        mutating func observe(_ event: FrameEvent, sequence: UInt64, arrival: Double) {
            let index = Int(sequence % UInt64(tags.count))
            let tag = tags[index].flatMap { $0.sequence == sequence ? $0 : nil }
            let adaptive = requested == .adaptive && (tag == nil || tag?.epoch == controller.transitions)
            switch event {
            case .received: counts.received += 1
            case .decoded: counts.decoded += 1
            case .rejected: counts.rejected += 1
            case .reused: counts.reused += 1
            case .replaced:
                counts.replaced += 1
                if adaptive { controller.drop() }
            case .submitted:
                counts.submitted += 1
                tags[index] = Submission(sequence: sequence, mode: controller.current, epoch: controller.transitions)
            case .completed(let ms):
                counts.completed += 1
                guard ms.isFinite, ms > 0, ms < 86_400_000 else {
                    counts.gpuTimeUnavailable += 1
                    return
                }
                gpu.add(ms)
                if let tag { gpuByMode[tag.mode, default: Timing()].add(ms) }
                if adaptive { controller.completed(ms) }
            case .skipped:
                counts.skipped += 1
                if adaptive { controller.drop() }
            case .failed:
                counts.failed += 1
                if adaptive { controller.drop() }
            case .presented(let time):
                guard time.isFinite, time > 0 else {
                    counts.skipped += 1
                    if adaptive { controller.drop() }
                    return
                }
                counts.presented += 1
                if arrival > 0 { latency.add((time - arrival) * 1_000) }
                guard time > lastPresented else {
                    counts.outOfOrderPresentation += 1
                    return
                }
                if lastPresented > 0 {
                    let interval = time - lastPresented
                    cadence.add(interval * 1_000)
                    // A cadence proxy for 60 Hz, not a scheduled deadline.
                    // Don't penalize a matching 30 Hz source or a network gap.
                    if interval > 0.025 {
                        counts.gapsOver25ms += 1
                        if adaptive, arrival > lastArrival, arrival - lastArrival < 0.025 {
                            controller.gap()
                        }
                    }
                }
                lastPresented = time
                lastArrival = arrival
            }
        }
    }

    private let lock = NSLock()
    private var earliestArrival = 0.0
    private var session = Session(generation: 0, quality: .adaptive, now: CACurrentMediaTime())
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
            earliestArrival = rejectEarlier ? now : 0
            session = Session(generation: generation, quality: quality, now: now)
        }
    }

    func record(_ event: FrameEvent, sequence: UInt64, arrival: Double, generation: UInt64) {
        lock.withLock {
            guard session.generation == generation, arrival >= earliestArrival else { return }
            session.observe(event, sequence: sequence, arrival: arrival)
        }
    }

    func recommendedQuality() -> Quality {
        let thermal = ProcessInfo.processInfo.thermalState
        return lock.withLock {
            if session.requested == .adaptive {
                session.controller.update(now: CACurrentMediaTime(), thermal: thermal, memory: memory)
            }
            return session.controller.current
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
            let c = session.counts
            let pressure = memory.contains(.critical) ? "critical" : memory.contains(.warning) ? "warning" : "normal"
            var perMode: [String: Timing.Summary] = [:]
            for (mode, timing) in session.gpuByMode { perMode[mode.rawValue] = timing.summary }
            return Summary(generation: session.generation, quality: session.requested.rawValue,
                           effectiveQuality: session.controller.current.rawValue,
                           thermal: thermal, memoryPressure: pressure, transitions: session.controller.transitions,
                           lastTransition: session.controller.lastReason, elapsedSeconds: CACurrentMediaTime() - session.start,
                           counts: c, gpuMS: session.gpu.summary, arrivalToPresentationMS: session.latency.summary,
                           presentationIntervalMS: session.cadence.summary, gpuMSByQuality: perMode,
                           presentedPerReceived: c.received > 0 ? Double(c.presented) / Double(c.received) : nil)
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
        \(s.effectiveQuality) · thermal \(s.thermal) · memory \(s.memoryPressure)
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
