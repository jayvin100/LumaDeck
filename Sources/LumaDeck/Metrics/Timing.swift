import Foundation

// Observations of our window only. A missing tick is not evidence of
// uninterrupted fullscreen or a particular macOS presentation mode.
struct DisplaySample {
    let visible, fullscreen, active, key, transitioning, overlay, badge, lowPower, hdr: Bool
    let headroom: Double?
    /// The stream's HDR peak in cd/m². `assumedPeak` marks a stream that declared none.
    var peak: Double?
    var assumedPeak = false
    /// The app last saw the pointer move and has not hidden it since. Not proof of what the system draws.
    var pointer = false
}

struct DisplaySamples: Encodable {
    var ticks = 0, visible = 0, fullscreen = 0, active = 0, key = 0, transitioning = 0
    var overlay = 0, badge = 0, lowPower = 0, hdr = 0, pointer = 0
    var minHeadroom, maxHeadroom: Double?
    var maxPeak: Double?
    var assumedPeak = 0

    mutating func add(_ sample: DisplaySample) {
        ticks += 1
        if sample.visible { visible += 1 }
        if sample.fullscreen { fullscreen += 1 }
        if sample.active { active += 1 }
        if sample.key { key += 1 }
        if sample.transitioning { transitioning += 1 }
        if sample.overlay { overlay += 1 }
        if sample.badge { badge += 1 }
        if sample.lowPower { lowPower += 1 }
        if sample.hdr { hdr += 1 }
        if sample.pointer { pointer += 1 }
        if let h = sample.headroom, h > 0, h.isFinite {
            minHeadroom = min(minHeadroom ?? h, h)
            maxHeadroom = max(maxHeadroom ?? h, h)
        }
        if let peak = sample.peak { maxPeak = max(maxPeak ?? peak, peak) }
        if sample.assumedPeak { assumedPeak += 1 }
    }
}

/// Lifetime moments and a fixed-size histogram. Quantiles are upper bin edges,
/// in ms. Omit quantiles in the overflow bin rather than inventing a time.
struct Timing {
    struct Summary: Encodable {
        let count, overflow: Int
        let mean, variance, max, p50, p90, p95, p99: Double?
    }

    private var bins = [Int](repeating: 0, count: 1024)
    private var zeros = 0
    private(set) var count = 0
    private var mean = 0.0, m2 = 0.0, peak = 0.0

    mutating func add(_ milliseconds: Double, includeZero: Bool = false) {
        guard milliseconds.isFinite, milliseconds > 0 || (includeZero && milliseconds == 0),
              milliseconds < 86_400_000 else { return }
        count += 1
        let delta = milliseconds - mean
        mean += delta / Double(count)
        m2 += delta * (milliseconds - mean)
        peak = max(peak, milliseconds)
        if milliseconds == 0 { zeros += 1; return }
        let index = min(bins.count - 1, max(0, Int(ceil(milliseconds * 8)) - 1))
        bins[index] += 1
    }

    func percentile(_ percent: Int) -> Double? {
        guard count > 0 else { return nil }
        var remaining = (count * percent + 99) / 100 - zeros
        if remaining <= 0 { return 0 }
        for i in 0..<(bins.count - 1) {
            remaining -= bins[i]
            if remaining <= 0 { return Double(i + 1) / 8 }
        }
        return nil
    }

    var summary: Summary {
        Summary(count: count, overflow: bins.last ?? 0,
                mean: count > 0 ? mean : nil,
                variance: count > 0 ? m2 / Double(count) : nil,
                max: count > 0 ? peak : nil,
                p50: percentile(50), p90: percentile(90),
                p95: percentile(95), p99: percentile(99))
    }
}

/// Compare with an ideal 120 Hz clock. This cannot identify the panel's
/// actual refresh rate. The six bins partition the positive timing samples.
struct Grid120Hz: Encodable {
    private(set) var one = 0, two = 0, three = 0, four = 0, fiveOrMore = 0, offGrid = 0
    private(set) var over26ms = 0
    var count: Int { one + two + three + four + fiveOrMore + offGrid }

    mutating func add(_ ms: Double) {
        guard ms.isFinite, ms > 0, ms < 86_400_000 else { return }
        if ms > 26 { over26ms += 1 }
        let step = 1000.0 / 120
        let periods = (ms / step).rounded()
        guard periods >= 1, abs(ms - periods * step) <= 0.5 else {
            offGrid += 1
            return
        }
        switch Int(periods) {
        case 1: one += 1
        case 2: two += 1
        case 3: three += 1
        case 4: four += 1
        default: fiveOrMore += 1
        }
    }
}
