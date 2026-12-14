import Foundation

/// Picture spacing on a 30-in-60 stream. Everything here uses only what a
/// player has when a picture arrives: its encoded size, whether it is a
/// keyframe, and when it and the pictures before it arrived.

/// A picture is small when its encoded size is at most half that of the
/// picture before it. Nothing else carries over, so one unusually large
/// picture misleads the rule for a single picture and no longer. A keyframe
/// is always large. Intra coding makes it several times the size of the same
/// content coded as a difference, so the picture after it is compared with
/// the last ordinary large picture instead, and is large when there is none.
struct SizeRule {
    private var previous: Int?
    private var ordinary: Int?

    mutating func small(bytes: Int, keyframe: Bool) -> Bool {
        if keyframe {
            previous = ordinary
            return false
        }
        let small = previous.map { 2 * bytes <= $0 } ?? false
        if !small { ordinary = bytes }
        previous = bytes
        return small
    }

    /// The first slice decides. Parameter sets, delimiters and SEI come before it.
    static func keyframe(_ bytes: UnsafeRawBufferPointer) -> Bool {
        var zeros = 0
        for i in bytes.indices {
            let byte = bytes[i]
            if byte == 0 { zeros += 1; continue }
            if byte == 1, zeros >= 2, i + 1 < bytes.count {
                let type = (bytes[i + 1] >> 1) & 63
                if type < 32 { return (16...21).contains(type) }
            }
            zeros = 0
        }
        return false
    }
}

/// A source clock fitted to the arrivals of large pictures, using only those
/// that have arrived by the time a picture is drawn. The first twenty arrivals
/// are averaged, then phase and period follow slowly, so 0.7 ms of arrival
/// jitter leaves about 0.1 ms on the clock.
struct SourceClock {
    private var sequence: UInt64 = 0
    private var time = 0.0
    private var period: Double
    private var count = 0

    /// `period` is the nominal time between consecutive pictures, in seconds.
    init(period: Double) { self.period = period }

    mutating func observe(_ sequence: UInt64, arrival: Double) {
        guard count > 0 else {
            self.sequence = sequence
            time = arrival
            count = 1
            return
        }
        guard sequence > self.sequence else { return }
        let steps = Double(sequence - self.sequence)
        let predicted = time + steps * period
        let error = arrival - predicted
        count += 1
        time = predicted + max(0.05, 1 / Double(count)) * error
        if count > 20 { period += 0.00128 * error / steps }
        self.sequence = sequence
    }

    /// The source time of any picture, counted in periods from the last large arrival.
    /// A picture drawn late can precede that arrival. Nil before any large picture.
    func time(of sequence: UInt64) -> Double? {
        count > 0 ? time + Double(Int64(sequence) - Int64(self.sequence)) * period : nil
    }
}

/// One row per picture, written after the run. Times are host-clock seconds.
struct PictureRecord {
    var bytes = 0
    var keyframe = false, small = false, held = false
    var decoded = 0.0, submitted = 0.0, gpuStart = 0.0, target = 0.0

    static let header = "sequence,measured,bytes,keyframe,class,arrival,decoded,submitted,gpuStart,gpuEnd,presented,"
        + "target,held,drawableWaitMS,outcome\n"

    static func time(_ value: Double) -> String { value > 0 ? String(format: "%.6f", value) : "" }
}

enum SpacingChecks {
    static func verify() {
        // Strict alternation, a run of small pictures, shrinking large ones and keyframes.
        var rule = SizeRule()
        let stream: [(Int, Bool, Bool)] = [
            (130_000, true, false), (1_500, false, false), (29_000, false, false), (1_500, false, true),
            (30_000, false, false), (15_000, false, true), (2_000, false, true), (22_000, false, false),
            (12_000, false, false), (140_000, true, false), (1_000, false, true), (7_000, false, false),
            (3_400, false, true), (3_600, false, false)
        ]
        for (index, (bytes, key, expected)) in stream.enumerated() {
            guard rule.small(bytes: bytes, keyframe: key) == expected else { stop("Size rule self-test failed at \(index)") }
        }
        // A picture seven times the usual size, as a live stream sends after a stall:
        // one wrong answer, then the alternation is found again.
        var stall = SizeRule()
        let outlier = [(25_000, false), (2_000, true), (150_000, false), (26_000, true), (2_000, true),
                       (25_000, false), (2_000, true), (24_000, false)]
        guard outlier.allSatisfy({ stall.small(bytes: $0.0, keyframe: false) == $0.1 })
        else { stop("Size rule did not recover from one large picture") }
        var control = SizeRule()
        let even = [700_000, 300_000, 290_000, 310_000, 250_000, 280_000, 800_000, 300_000]
        guard even.enumerated().allSatisfy({ !control.small(bytes: $1, keyframe: $0 == 0 || $0 == 6) })
        else { stop("Size rule fired on evenly sized pictures") }

        let idr: [UInt8] = [0, 0, 0, 1, 0x46, 1, 0x50, 0, 0, 0, 1, 0x40, 1, 0, 0, 0, 1, 0x26, 1, 0xAF]
        let trail: [UInt8] = [0, 0, 0, 1, 0x46, 1, 0x50, 0, 0, 1, 0x02, 1, 0xD0]
        guard idr.withUnsafeBytes(SizeRule.keyframe), !trail.withUnsafeBytes(SizeRule.keyframe),
              ![UInt8]([0, 0, 1, 0x46, 1]).withUnsafeBytes(SizeRule.keyframe) else { stop("Keyframe scan self-test failed") }

        // The live profile: rate, both interval classes, their spread and repeatability.
        let profile = Profile.live5994
        let count = 120 + profile.measuredCount
        let at = (0...count).map { Double(profile.deadlineNS(at: $0)) / 1e6 }
        var into = [[Double](), [Double]()]
        for i in 1...count { into[i % 2].append(at[i] - at[i - 1]) }
        func moments(_ values: [Double]) -> (mean: Double, sd: Double) {
            let mean = values.reduce(0, +) / Double(values.count)
            return (mean, (values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(values.count)).squareRoot())
        }
        let large = moments(into[0]), small = moments(into[1])
        let jitter = (0..<count).map { Profile.liveJitterMicroseconds(at: $0) }
        guard abs(large.mean - 18.967) < 0.05, abs(small.mean - 14.4) < 0.05,
              (0.9...1.1).contains(large.sd), (0.9...1.1).contains(small.sd),
              abs((at[count] - at[0]) / Double(count) - 1001.0 / 60) < 0.002,
              jitter.allSatisfy({ abs($0) <= 2450 }), abs(Double(jitter.reduce(0, +)) / Double(count)) < 40,
              (1...count).allSatisfy({ at[$0] - at[$0 - 1] > 9 }),
              (0..<count).allSatisfy({ profile.microseconds(at: $0) > 0 }),
              profile.microseconds(at: 777) == profile.microseconds(at: 777),
              Set(jitter.prefix(64)).count > 48 else { stop("Live arrival profile self-test failed") }

        // The fitted clock: fed large arrivals only, it must settle on their
        // mean phase and place each refinement one period after its picture.
        var clock = SourceClock(period: profile.period)
        guard clock.time(of: 1) == nil else { stop("Source clock answered before any arrival") }
        var worst = 0.0, squares = 0.0, samples = 0
        for index in stride(from: 0, to: count, by: 2) {
            let sequence = UInt64(index + 1)
            clock.observe(sequence, arrival: at[index] / 1000)
            guard let fitted = clock.time(of: sequence), let next = clock.time(of: sequence + 1),
                  let before = clock.time(of: max(sequence, 3) - 2), sequence < 3 || abs(fitted - before - 2 * (next - fitted)) < 1e-9
            else { stop("Source clock lost") }
            guard index >= 120 else { continue }
            let truth = (Double(index) * profile.period * 1000 + 5) / 1000
            worst = max(worst, abs(fitted - truth))
            squares += (fitted - truth) * (fitted - truth)
            samples += 1
            guard abs(next - fitted - profile.period) < 2e-5 else { stop("Source clock period drifted") }
        }
        guard worst < 0.0006, (squares / Double(samples)).squareRoot() < 0.0002
        else { stop("Source clock self-test failed") }
    }
}
