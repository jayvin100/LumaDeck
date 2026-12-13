import Foundation

/// Lifetime moments and a fixed-size histogram. Quantiles are upper bin edges,
/// in ms. Omit quantiles in the overflow bin rather than inventing a time.
struct Timing {
    struct Summary: Encodable {
        let count, overflow: Int
        let mean, variance, max, p50, p90, p95, p99: Double?
    }

    private var bins = [Int](repeating: 0, count: 1024)
    private(set) var count = 0
    private var mean = 0.0, m2 = 0.0, peak = 0.0

    mutating func add(_ milliseconds: Double) {
        guard milliseconds.isFinite, milliseconds > 0, milliseconds < 86_400_000 else { return }
        count += 1
        let delta = milliseconds - mean
        mean += delta / Double(count)
        m2 += delta * (milliseconds - mean)
        peak = max(peak, milliseconds)
        let index = min(bins.count - 1, max(0, Int(ceil(milliseconds * 8)) - 1))
        bins[index] += 1
    }

    func percentile(_ percent: Int) -> Double? {
        guard count > 0 else { return nil }
        var remaining = (count * percent + 99) / 100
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
