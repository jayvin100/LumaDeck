import Foundation

enum Schedule: String {
    case arrival, link, target, split, fresh, minimum
    case splitTarget = "split-target"

    var timed: Bool { self == .target || self == .splitTarget }
    var early: Bool { self == .split || self == .splitTarget }
}

/// Delay compressed input *before* stamping its host arrival. Remain on
/// the lab's serial queue while borrowing its bytes. No copied or fake frames.
enum Profile: String {
    case steady, jitter, burst, paired

    // Absolute offsets keep a late wake from moving the remaining deadlines.
    func deadlineNS(at index: Int) -> UInt64 {
        UInt64(index) * 1_000_000_000 / 60 + UInt64(microseconds(at: index)) * 1000
    }

    func microseconds(at index: Int) -> Int {
        switch self {
        case .steady: return 0
        case .jitter:
            let delays = [0, 4, 1, 3, 6, 2, 0, 5, 2, 1, 5, 0, 6, 3, 1]
            return delays[index % delays.count] * 1000
        case .paired:
            // Alternating ~28.7 / 4.7 ms interarrivals. The first frame is
            // on time. No capture or per-frame trace is used.
            return index.isMultiple(of: 2) ? 0 : 12_000
        case .burst:
            // Once per half-second compress a pair to ~2.7 ms apart.
            return index % 30 == 14 ? 14_000 : 0
        }
    }
}

struct Trial {
    let schedule: Schedule
    let profile: Profile
    let targetDelayMS: Double?
    let minimumMS: Double?

    init?(_ args: [String]) {
        guard (5...7).contains(args.count), let schedule = Schedule(rawValue: args[3]),
              let profile = Profile(rawValue: args.count >= 6 ? args[5] : "steady"),
              let ms = Double(args.count == 7 ? args[6] : "12"), (1...33).contains(ms)
        else { return nil }
        self.schedule = schedule
        self.profile = profile
        targetDelayMS = schedule.timed ? ms : nil
        minimumMS = schedule == .minimum ? ms : nil
    }

    static func verify() {
        let base = ["present", "verify", "Playback", "arrival", "fixture"]
        let split = ["present", "bench", "Playback", "split-target", "fixture", "jitter", "14"]
        let minimum = ["present", "bench", "Playback", "minimum", "fixture", "paired", "13.5"]
        guard Trial(minimum)?.minimumMS == 13.5, Trial(minimum)?.targetDelayMS == nil,
              Trial(base)?.profile == .steady, Trial(base)?.targetDelayMS == nil,
              let trial = Trial(split), trial.schedule.early, trial.schedule.timed,
              trial.targetDelayMS == 14, Trial(base + ["other"]) == nil,
              Trial(base + ["jitter", "nan"]) == nil, Trial(base + ["burst", "34"]) == nil else {
            stop("Trial parsing self-test failed")
        }
        for profile in [Profile.steady, .jitter, .burst, .paired] {
            let delays = (0..<120).map { profile.microseconds(at: $0) }
            guard profile.deadlineNS(at: 600) == 10_000_000_000,
                  (1...720).allSatisfy({ profile.deadlineNS(at: $0) > profile.deadlineNS(at: $0 - 1) }),
                  delays[0] == 0, delays.min() == 0,
                  delays.max() == (profile == .steady ? 0 : profile == .jitter ? 6000 : profile == .paired ? 12000 : 14000),
                  delays == (120..<240).map({ profile.microseconds(at: $0) }) else {
                stop("Input profile self-test failed")
            }
        }
    }
}
