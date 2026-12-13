import Foundation
import QuartzCore

/// Per-source attribution is restricted to this short, synthetic experiment.
final class Delivery: @unchecked Sendable {
    private struct Source {
        var arrival = 0.0, shown = 0.0, gpu = 0.0
        var discardedGPU = 0.0
        var waitMS = 0.0, gpuEnd = 0.0
        var decoded = false, replaced = false, submitted = false, skipped = false, rejected = false
        var targeted = false, lateTarget = false
    }
    private let lock = NSLock()
    private var slots: [Source]
    private let warmup: Int

    private let profile: Profile

    init(warmup: Int, count: Int, profile: Profile = .steady) {
        self.profile = profile
        self.warmup = warmup
        slots = Array(repeating: Source(), count: count + warmup)
    }

    // Anchor warmup and measurement separately, so a slow cold decoder setup
    // cannot put all measured targets in the past. Never rephase on jitter.
    func target(_ sequence: UInt64, delayMS: Double, now: Double) -> Double {
        lock.withLock {
            let i = Int(sequence - 1)
            let first = i < warmup ? 0 : warmup
            let origin = slots[first].arrival
            guard origin > 0, slots[i].arrival > 0, !slots[i].targeted else { stop("Invalid target") }
            let time = origin + profile.nominal(at: i, anchoredAt: first) + delayMS / 1000
            slots[i].targeted = true
            slots[i].lateTarget = now >= time
            return time
        }
    }

    func discard(_ sequence: UInt64, _ gpuMS: Double) {
        lock.withLock { slots[Int(sequence - 1)].discardedGPU = gpuMS }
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
            case .replacedAfterWait(let wait):
                slots[i].replaced = true
                slots[i].waitMS = wait
            case .submitted: slots[i].submitted = true
            case .completed(let ms, let wait, let end):
                guard ms.isFinite, ms > 0 else { stop("GPU timing unavailable") }
                slots[i].gpu = ms
                slots[i].waitMS = wait
                slots[i].gpuEnd = end
            case .skipped: slots[i].skipped = true
            case .presented(let at):
                guard slots[i].shown == 0, at.isFinite, at > arrival else { stop("Invalid presentation") }
                slots[i].shown = at
            case .rejected: slots[i].rejected = true
            case .failed, .reused, .cancelled: stop("Unexpected frame event")
            }
        }
    }

    func completedHandoff(after sequence: Int) -> Bool {
        lock.withLock {
            guard slots.indices.contains(sequence), slots[sequence - 1].replaced,
                  slots[sequence - 1].waitMS >= 35,
                  let next = slots[sequence...].first(where: { $0.submitted }) else { return false }
            return next.waitMS == 0 && next.gpu > 0 && next.shown > 0
        }
    }

    // Classify only displayed pictures with a trusted GPU endpoint. No
    // assumption about panel refresh or the cause of time spent after GPU.
    struct Deadlines: Encodable {
        var onTime = 0, gpuFinishedLate = 0, displayedLateAfterGPU = 0, unknown = 0
        mutating func add(arrival: Double, gpuEnd: Double, shown: Double) {
            let deadline = arrival + 0.025
            if shown <= deadline { onTime += 1 }
            else if gpuEnd <= arrival || gpuEnd > shown || !gpuEnd.isFinite { unknown += 1 }
            else if gpuEnd > deadline { gpuFinishedLate += 1 }
            else { displayedLateAfterGPU += 1 }
        }
    }

    struct Report: Encodable {
        let due, presented, replaced, skipped, withinOnePeriod, within25ms, withinTwoPeriods, gapsOver25ms: Int
        let rejected, targeted, lateTargets, scheduledOnePeriod, scheduled25ms, scheduledTwoPeriods: Int
        let inputFPS, firstArrival, lastArrival, maxSourceLatenessMS, maxProfileErrorMS: Double
        let displayGrid120Hz, postGPUGrid120Hz: Grid120Hz
        let displayDeadlines: Deadlines
        let drawableWaitMS, replacedDrawableWaitMS, gpuEndToDisplayMS: Timing.Summary
        let gpuMS, discardedGPUMS, latencyMS, intervalMS, inputIntervalMS: Timing.Summary
    }

    static func verifyAccounting() {
        var misses = Deadlines()
        for (end, shown) in [(1.021, 1.025), (1.025, 1.032), (1.027, 1.032), (0.0, 1.032)] {
            misses.add(arrival: 1, gpuEnd: end, shown: shown)
        }
        guard misses.onTime == 1, misses.displayedLateAfterGPU == 1,
              misses.gpuFinishedLate == 1, misses.unknown == 1 else { stop("Deadline classification failed") }
        let test = Delivery(warmup: 1, count: 5)
        let times = [0.80, 1.0, 1.017, 1.033, 1.08, 1.084]
        for (index, t) in times.enumerated() {
            func add(_ event: FrameEvent) { test.record(event, UInt64(index + 1), t) }
            add(.received)
            if index == 5 { add(.rejected); continue }
            add(.decoded)
            if index == 2 { test.discard(3, 4.5); add(.replacedAfterWait(waitMS: 17)); continue }
            let target = test.target(UInt64(index + 1), delayMS: 12, now: t + 0.002)
            let origin = index == 0 ? t : 1.0
            guard abs(target - (origin + Double(max(index - 1, 0)) / 60 + 0.012)) < 1e-9 else {
                stop("Target phase self-test failed")
            }
            add(.submitted)
            guard test.report() == nil else { stop("Accepted incomplete callbacks") }
            add(.completed(gpuMS: 5, waitMS: index == 4 ? 0 : 2, gpuEnd: t + 0.006))
            if index == 3 { add(.skipped) }
            else { add(.presented(at: t + 0.01)) }
        }
        guard let s = test.report(), s.due == 5, s.presented == 2, s.gpuMS.count == 3,
              s.drawableWaitMS.count == 3, abs((s.drawableWaitMS.mean ?? 0) - 4.0 / 3) < 1e-9,
              s.gpuEndToDisplayMS.count == 2,
              s.replacedDrawableWaitMS.count == 1, s.replacedDrawableWaitMS.mean == 17,
              s.displayGrid120Hz.count == 1, s.displayGrid120Hz.over26ms == 1,
              s.postGPUGrid120Hz.offGrid == 2, s.postGPUGrid120Hz.count == s.gpuEndToDisplayMS.count,
              abs((s.gpuEndToDisplayMS.mean ?? 0) - 4) < 0.001,
              s.rejected == 1, s.targeted == 3, s.lateTargets == 1, s.inputIntervalMS.count == 4,
              s.discardedGPUMS.mean == 4.5, s.scheduled25ms == 1, s.within25ms == 2,
              s.skipped == 1, s.replaced == 1, s.withinOnePeriod == 2, s.withinTwoPeriods == 2,
              s.scheduledOnePeriod == 1, s.scheduledTwoPeriods == 1, s.gapsOver25ms == 1,
              abs(s.maxSourceLatenessMS - 30) < 0.001, abs(s.maxProfileErrorMS - 30) < 0.001 else { stop("Frame accounting self-test failed") }

        let profile = Profile.jitter5994
        let replay = Delivery(warmup: 120, count: profile.measuredCount, profile: profile)
        for i in 0..<(120 + profile.measuredCount) {
            let seq = UInt64(i + 1)
            let arrival = 100 + Double(profile.deadlineNS(at: i)) / 1e9
            let shown = 100 + Double(i) * 1001 / 60000 + 0.012
            replay.record(.received, seq, arrival)
            replay.record(.decoded, seq, arrival)
            let target = replay.target(seq, delayMS: 12, now: arrival + 0.002)
            guard abs(target - shown) < 2e-9 else { stop("Fractional target drift") }
            replay.record(.submitted, seq, arrival)
            replay.record(.completed(gpuMS: 3, waitMS: 1, gpuEnd: arrival + 0.005), seq, arrival)
            replay.record(.presented(at: shown), seq, arrival)
        }
        guard let long = replay.report(), long.scheduledOnePeriod == 2160, long.withinOnePeriod == 2160,
              long.displayGrid120Hz.two == 2159, long.maxProfileErrorMS < 1e-6,
              abs(long.maxSourceLatenessMS - 6) < 1e-6 else { stop("Fractional accounting self-test failed") }
    }

    func report() -> Report? {
        lock.withLock {
            guard slots.allSatisfy({ frame in
                guard frame.arrival > 0 else { return false }
                if frame.submitted {
                    return frame.decoded && !frame.rejected && !frame.replaced && frame.gpu > 0 &&
                           frame.skipped != (frame.shown > 0) && frame.discardedGPU == 0
                }
                return (frame.rejected != frame.replaced) && (frame.rejected || frame.decoded) &&
                       frame.gpu == 0 && !frame.skipped && frame.shown == 0 && !frame.targeted
            }) else { return nil }
            let frames = slots.dropFirst(warmup)
            var gpu = Timing(), latency = Timing(), intervals = Timing()
            var discarded = Timing(), inputIntervals = Timing()
            var waits = Timing(), replacementWaits = Timing(), postGPU = Timing()
            var displayGrid = Grid120Hz(), postGPUGrid = Grid120Hz()
            var previous = 0.0, fast = 0, two = 0, gaps = 0
            var deadlines = Deadlines()
            let start = frames.first!.arrival
            var scheduledFast = 0, scheduledMiddle = 0, scheduledTwo = 0, lateness = 0.0
            var lastInput = start, profileError = 0.0
            for (offset, f) in frames.enumerated() {
                // Compare the source clock and the deliberately delayed profile.
                let nominal = start + profile.nominal(at: warmup + offset, anchoredAt: warmup)
                let requested = profile.deadlineNS(at: warmup + offset) - profile.deadlineNS(at: warmup)
                profileError = max(profileError, abs(f.arrival - start - Double(requested) / 1e9))
                lateness = max(lateness, f.arrival - nominal)
                if offset > 0 {
                    guard f.arrival > lastInput else { stop("Nonmonotonic input") }
                    inputIntervals.add(1000 * (f.arrival - lastInput))
                }
                lastInput = f.arrival
                if f.replaced { replacementWaits.add(f.waitMS) }
                if f.submitted {
                    waits.add(f.waitMS, includeZero: true)
                    gpu.add(f.gpu)
                }
                if f.discardedGPU > 0 { discarded.add(f.discardedGPU) }
                if f.shown == 0 { continue }
                if f.gpuEnd > 0 {
                    let ms = 1000 * (f.shown - f.gpuEnd)
                    postGPU.add(ms)
                    postGPUGrid.add(ms)
                }
                if f.shown <= nominal + profile.period { scheduledFast += 1 }
                if f.shown <= nominal + 0.025 { scheduledMiddle += 1 }
                if f.shown <= nominal + 2 * profile.period { scheduledTwo += 1 }
                let delay = f.shown - f.arrival
                if delay <= profile.period { fast += 1 }
                deadlines.add(arrival: f.arrival, gpuEnd: f.gpuEnd, shown: f.shown)
                if delay <= 2 * profile.period { two += 1 }
                latency.add(delay * 1000)
                guard f.shown > previous else { stop("Nonmonotonic presentation time in source order") }
                if previous > 0 {
                    intervals.add(1000 * (f.shown - previous))
                    displayGrid.add(1000 * (f.shown - previous))
                    if f.shown - previous > 0.025 { gaps += 1 }
                }
                previous = f.shown
            }
            guard latency.count > 1 else { stop("No sustained presentation") }
            return Report(due: frames.count, presented: latency.count, replaced: frames.filter(\.replaced).count,
                          skipped: frames.filter(\.skipped).count, withinOnePeriod: fast, within25ms: deadlines.onTime,
                          withinTwoPeriods: two, gapsOver25ms: gaps,
                          rejected: frames.filter(\.rejected).count, targeted: frames.filter(\.targeted).count,
                          lateTargets: frames.filter(\.lateTarget).count, scheduledOnePeriod: scheduledFast,
                          scheduled25ms: scheduledMiddle, scheduledTwoPeriods: scheduledTwo,
                          inputFPS: Double(frames.count - 1) / (frames.last!.arrival - start),
                          firstArrival: start, lastArrival: frames.last!.arrival, maxSourceLatenessMS: 1000 * lateness,
                          maxProfileErrorMS: 1000 * profileError,
                          displayGrid120Hz: displayGrid, postGPUGrid120Hz: postGPUGrid,
                          displayDeadlines: deadlines,
                          drawableWaitMS: waits.summary, replacedDrawableWaitMS: replacementWaits.summary,
                          gpuEndToDisplayMS: postGPU.summary,
                          gpuMS: gpu.summary, discardedGPUMS: discarded.summary, latencyMS: latency.summary,
                          intervalMS: intervals.summary, inputIntervalMS: inputIntervals.summary)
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
