import Foundation
import QuartzCore

/// Per-source attribution is restricted to this short, synthetic experiment.
final class Delivery: @unchecked Sendable {
    private struct Source {
        var arrival = 0.0, shown = 0.0, gpu = 0.0
        var decoded = false, replaced = false, submitted = false, skipped = false
    }
    private let lock = NSLock()
    private var slots: [Source]
    private let warmup: Int

    init(warmup: Int, count: Int) {
        self.warmup = warmup
        slots = Array(repeating: Source(), count: count + warmup)
    }

    func record(_ event: FrameEvent, _ sequence: UInt64, _ arrival: Double) {
        lock.withLock {
            guard sequence >= 1, sequence <= slots.count else { stop("Unexpected sequence") }
            let i = Int(sequence - 1)
            switch event {
            case .received:
                guard slots[i].arrival == 0 else { stop("Duplicate arrival") }
                slots[i].arrival = arrival
            case .decoded: slots[i].decoded = true
            case .replaced: slots[i].replaced = true
            case .submitted: slots[i].submitted = true
            case .completed(let ms):
                guard ms.isFinite, ms > 0 else { stop("GPU timing unavailable") }
                slots[i].gpu = ms
            case .skipped: slots[i].skipped = true
            case .presented(let at):
                guard slots[i].shown == 0, at.isFinite, at > arrival else { stop("Invalid presentation") }
                slots[i].shown = at
            case .failed, .rejected, .reused: stop("Unexpected frame event")
            }
        }
    }

    struct Report: Encodable {
        let due, presented, replaced, skipped, withinOnePeriod, within25ms, withinTwoPeriods, gapsOver25ms: Int
        let scheduledOnePeriod, scheduledTwoPeriods: Int
        let inputFPS, firstArrival, lastArrival, maxSourceLatenessMS: Double
        let gpuMS, latencyMS, intervalMS: Timing.Summary
    }

    static func verifyAccounting() {
        let test = Delivery(warmup: 1, count: 4)
        let times = [0.98, 1.0, 1.017, 1.033, 1.08]
        for (index, t) in times.enumerated() {
            func add(_ event: FrameEvent) { test.record(event, UInt64(index + 1), t) }
            add(.received)
            add(.decoded)
            if index == 2 { add(.replaced); continue }
            add(.submitted)
            add(.completed(gpuMS: 5))
            if index == 3 { add(.skipped) }
            else { add(.presented(at: t + 0.01)) }
        }
        guard let s = test.report(), s.due == 4, s.presented == 2, s.gpuMS.count == 3,
              s.skipped == 1, s.replaced == 1, s.withinOnePeriod == 2, s.withinTwoPeriods == 2,
              s.scheduledOnePeriod == 1, s.scheduledTwoPeriods == 1, s.gapsOver25ms == 1,
              abs(s.maxSourceLatenessMS - 30) < 0.001 else { stop("Frame accounting self-test failed") }
    }

    func report() -> Report? {
        lock.withLock {
            guard slots.allSatisfy({ frame in
                frame.arrival > 0 && frame.decoded && frame.replaced != frame.submitted &&
                (frame.submitted ? frame.gpu > 0 && frame.skipped != (frame.shown > 0)
                                 : frame.gpu == 0 && !frame.skipped && frame.shown == 0)
            }) else { return nil }
            let frames = slots.dropFirst(warmup)
            var gpu = Timing(), latency = Timing(), intervals = Timing()
            var previous = 0.0, fast = 0, middle = 0, two = 0, gaps = 0
            let start = frames.first!.arrival
            var scheduledFast = 0, scheduledTwo = 0, lateness = 0.0
            for (offset, f) in frames.enumerated() {
                // Keep a fixed 60 Hz clock even if the replay is late and rephases.
                let nominal = start + Double(offset) / 60
                lateness = max(lateness, f.arrival - nominal)
                if f.gpu > 0 { gpu.add(f.gpu) }
                if f.shown == 0 { continue }
                if f.shown <= nominal + 1.0 / 60 { scheduledFast += 1 }
                if f.shown <= nominal + 2.0 / 60 { scheduledTwo += 1 }
                let delay = f.shown - f.arrival
                if delay <= 1.0 / 60 { fast += 1 }
                if delay <= 0.025 { middle += 1 }
                if delay <= 2.0 / 60 { two += 1 }
                latency.add(delay * 1000)
                guard f.shown > previous else { stop("Nonmonotonic presentation time in source order") }
                if previous > 0 {
                    intervals.add(1000 * (f.shown - previous))
                    if f.shown - previous > 0.025 { gaps += 1 }
                }
                previous = f.shown
            }
            guard latency.count > 1 else { stop("No sustained presentation") }
            return Report(due: frames.count, presented: latency.count, replaced: frames.filter(\.replaced).count,
                          skipped: frames.filter(\.skipped).count, withinOnePeriod: fast, within25ms: middle,
                          withinTwoPeriods: two, gapsOver25ms: gaps,
                          scheduledOnePeriod: scheduledFast, scheduledTwoPeriods: scheduledTwo,
                          inputFPS: Double(frames.count - 1) / (frames.last!.arrival - start),
                          firstArrival: start, lastArrival: frames.last!.arrival, maxSourceLatenessMS: 1000 * lateness,
                          gpuMS: gpu.summary, latencyMS: latency.summary, intervalMS: intervals.summary)
        }
    }
}

/// At most one decoded image waits for the next CADisplayLink tick.
/// Never resubmit the last frame. Both strategies share the production renderer.
final class Feed: @unchecked Sendable {
    let renderer: Renderer
    let delivery: Delivery
    private let onTick: Bool
    private var pending: VideoFrame?
    private let lock = NSLock()

    init(_ renderer: Renderer, _ delivery: Delivery, onTick: Bool) {
        self.renderer = renderer
        self.delivery = delivery
        self.onTick = onTick
    }

    func offer(_ image: VideoFrame) {
        if !onTick { renderer.offer(image); return }
        let old = lock.withLock {
            defer { pending = image }
            return pending
        }
        if let old { delivery.record(.replaced, old.sequence, old.arrival) }
    }

    func tick() {
        let frame = lock.withLock {
            defer { pending = nil }
            return pending
        }
        if let frame { renderer.offer(frame) }
    }
}
