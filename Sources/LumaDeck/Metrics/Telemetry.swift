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
        let version = 2
        let generation: UInt64
        let quality, thermal, memoryPressure: String
        let elapsedSeconds: Double
        let counts: Counts
        let gpuMS, arrivalToPresentationMS, presentationIntervalMS: Timing.Summary
        let gpuMSByQuality: [String: Timing.Summary]
        let presentedPerReceived: Double?
    }

    private struct Session {
        let generation: UInt64
        let requested: Quality
        let start: Double
        var counts = Counts()
        var gpu = Timing(), latency = Timing(), cadence = Timing()
        var lastPresented = 0.0, lastArrival = 0.0

        init(generation: UInt64, quality: Quality, now: Double) {
            self.generation = generation
            requested = quality
            start = now
        }

        mutating func observe(_ event: FrameEvent, arrival: Double) {
            switch event {
            case .received: counts.received += 1
            case .decoded: counts.decoded += 1
            case .rejected: counts.rejected += 1
            case .reused: counts.reused += 1
            case .replaced:
                counts.replaced += 1
            case .submitted:
                counts.submitted += 1
            case .completed(let ms):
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
                if arrival > 0 { latency.add((time - arrival) * 1_000) }
                guard time > lastPresented else {
                    counts.outOfOrderPresentation += 1
                    return
                }
                if lastPresented > 0 {
                    let interval = time - lastPresented
                    cadence.add(interval * 1_000)
                    if interval > 0.025 { counts.gapsOver25ms += 1 }
                }
                lastPresented = time
                lastArrival = arrival
            }
        }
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
            earliestArrival = rejectEarlier ? now : 0
            session = Session(generation: generation, quality: quality, now: now)
        }
    }

    func record(_ event: FrameEvent, sequence: UInt64, arrival: Double, generation: UInt64) {
        lock.withLock {
            guard session.generation == generation, arrival >= earliestArrival else { return }
            session.observe(event, arrival: arrival)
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
            return Summary(generation: session.generation, quality: session.requested.rawValue,
                           thermal: thermal, memoryPressure: pressure, elapsedSeconds: CACurrentMediaTime() - session.start,
                           counts: c, gpuMS: session.gpu.summary, arrivalToPresentationMS: session.latency.summary,
                           presentationIntervalMS: session.cadence.summary, gpuMSByQuality: [session.requested.rawValue: session.gpu.summary],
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
