import Foundation
@testable import LumaDeck

/// Starting hypotheses, not validated limits. Counts GPU completions in
/// nonoverlapping 120-sample windows. The first excursion into a higher mode
/// is a probe. Failed probes increase the delay before another promotion.
struct QualityController {
    enum Quality { case adaptive, direct, spatial, advanced }
    private(set) var current: Quality
    private(set) var transitions = 0
    private(set) var lastReason = "start"
    private var changedAt: Double
    private var delay = 30.0
    private var good = 0, bad = 0
    private var drops = 0, presentGaps = 0
    private var window = Timing()

    init(_ requested: Quality, now: Double) {
        current = requested == .adaptive ? .spatial : requested
        changedAt = now
    }

    mutating func drop() { drops += 1 }
    mutating func gap() { presentGaps += 1 }

    mutating func completed(_ milliseconds: Double) {
        window.add(milliseconds)
        guard window.count == 120 else { return }
        let p95 = window.percentile(95) ?? .infinity
        let strained = p95 > 13 || drops >= 2 || (presentGaps >= 2 && p95 > 8)
        let spare = p95 <= (current == .direct ? 5 : 6.5) && drops == 0 && presentGaps == 0
        good = spare ? good + 1 : 0
        bad = strained ? bad + 1 : 0
        clearWindow()
    }

    private mutating func clearWindow() {
        window = Timing()
        drops = 0
        presentGaps = 0
    }

    private mutating func change(to quality: Quality, now: Double, reason: String) {
        guard current != quality else { return }
        if reason == "headroom" {
            if now - changedAt >= 300 { delay = 30 }
        } else if lastReason == "headroom" && now - changedAt <= 60 {
            delay = min(300, delay * 2)
        }
        transitions += 1
        changedAt = now
        lastReason = reason
        current = quality
        good = 0
        bad = 0
        clearWindow()
    }

    mutating func update(now: Double, thermal: ProcessInfo.ThermalState,
                         memory: DispatchSource.MemoryPressureEvent) {
        let lower: Quality = current == .advanced ? .spatial : .direct
        if thermal == .critical || memory.contains(.critical) {
            change(to: .direct, now: now, reason: "critical pressure")
            good = 0
        } else if thermal == .serious || memory.contains(.warning) {
            if lastReason != "pressure" || now - changedAt >= 10 {
                change(to: lower, now: now, reason: "pressure")
            }
            good = 0
        } else if bad >= 2 {
            change(to: lower, now: now, reason: "frame budget")
        } else if thermal != .nominal {
            good = 0
        } else if good >= 15 && now - changedAt >= delay {
            change(to: current == .direct ? .spatial : .advanced, now: now, reason: "headroom")
        }
    }
}
