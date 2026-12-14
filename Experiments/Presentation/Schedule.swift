import Foundation

/// Keep the historic passive lab and the production window separate.
/// Activity can be matched across both to isolate its effect.
struct DisplaySetup {
    let fullscreen, latencyCritical: Bool
    /// `system` hands highlights to the system tone mapper, as builds through 14 did.
    let systemToneMap: Bool

    init?(_ environment: [String: String]) {
        switch environment["LUMADECK_LAB_OUTPUT"] ?? "own" {
        case "own": systemToneMap = false
        case "system": systemToneMap = true
        default: return nil
        }
        switch environment["LUMADECK_LAB_SURFACE"] ?? "borderless" {
        case "borderless": fullscreen = false
        case "fullscreen": fullscreen = true
        default: return nil
        }
        switch environment["LUMADECK_LAB_ACTIVITY"] ?? (fullscreen ? "playback" : "critical") {
        case "playback": latencyCritical = false
        case "critical": latencyCritical = true
        default: return nil
        }
    }

    func accepts(_ size: CGSize) -> Bool {
        // A fullscreen space can reserve the area around the camera.
        size.width == 3024 && (fullscreen ? (1701...1964).contains(size.height) : size.height == 1964)
    }
}

enum Schedule: String {
    case arrival, link, target, split, fresh, minimum
    case splitTarget = "split-target"
    case duo, hint, hint120
    case splitDuo = "split-duo"
    case splitDuoTarget = "split-duo-target"
    /// Immediate arrival without waiting for the display's sync point.
    case unsynced
    case unsyncedDuo = "unsynced-duo"

    var timed: Bool { self == .target || self == .splitTarget || self == .splitDuoTarget }
    var early: Bool { self == .split || self == .splitTarget || self == .splitDuo || self == .splitDuoTarget }
    var doubleBuffered: Bool { self == .duo || self == .splitDuo || self == .splitDuoTarget || self == .unsyncedDuo }
    var displaySync: Bool { self != .unsynced && self != .unsyncedDuo }
    var requestsLink: Bool { self == .link || self == .hint || self == .hint120 }
    var minimumHz: Float { self == .hint120 ? 120 : 60 }
}

/// Delay compressed input *before* stamping its host arrival. Remain on
/// the lab's serial queue while borrowing its bytes. No copied or fake frames.
enum Profile: String {
    case steady, jitter, burst, paired, staggered
    case steady60, steady5994, jitter60, jitter5994

    private var clockNS: UInt64 {
        self == .steady5994 || self == .jitter5994 ? 1_001_000_000 : 1_000_000_000
    }
    var period: Double { Double(clockNS) / 60_000_000_000 }
    var measuredCount: Int {
        switch self {
        case .steady60, .steady5994, .jitter60, .jitter5994: return 2160
        default: return 600
        }
    }

    // The anchor is an actual arrival. Remove any injected delay there
    // before projecting the undisturbed source clock for timed presentation.
    func nominal(at index: Int, anchoredAt first: Int) -> Double {
        Double(index - first) * period - Double(microseconds(at: first)) / 1e6
    }

    // Absolute offsets keep a late wake from moving the remaining deadlines.
    func deadlineNS(at index: Int) -> UInt64 {
        UInt64(index) * clockNS / 60 + UInt64(microseconds(at: index)) * 1000
    }

    func microseconds(at index: Int) -> Int {
        switch self {
        case .steady, .steady60, .steady5994: return 0
        case .jitter, .jitter60, .jitter5994:
            let delays = [0, 4, 1, 3, 6, 2, 0, 5, 2, 1, 5, 0, 6, 3, 1]
            // In long runs, move the keyframes through every jitter phase.
            let rotation = self == .jitter ? 0 : index / 60
            return delays[(index + rotation) % delays.count] * 1000
        case .staggered:
            // Synthetic mix of evenly spaced inputs and occasional close pairs.
            let offsets = [0, 2, 12, 1, 3, 1, 0, 11, 0, 2, 0, 1, 12, 2, 0, 3, 1, 12, 1, 0]
            return offsets[index % offsets.count] * 1000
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
        let full = ["LUMADECK_LAB_SURFACE": "fullscreen"]
        let critical = full.merging(["LUMADECK_LAB_ACTIVITY": "critical"]) { _, new in new }
        guard let baseline = DisplaySetup([:]), let native = DisplaySetup(full),
              !baseline.fullscreen, baseline.latencyCritical, native.fullscreen, !native.latencyCritical,
              DisplaySetup(critical)?.latencyCritical == true,
              DisplaySetup(["LUMADECK_LAB_ACTIVITY": "playback"])?.latencyCritical == false,
              DisplaySetup(["LUMADECK_LAB_SURFACE": "typo"]) == nil,
              !baseline.systemToneMap, DisplaySetup(["LUMADECK_LAB_OUTPUT": "system"])?.systemToneMap == true,
              DisplaySetup(["LUMADECK_LAB_OUTPUT": "typo"]) == nil,
              DisplaySetup(["LUMADECK_LAB_ACTIVITY": "typo"]) == nil,
              baseline.accepts(CGSize(width: 3024, height: 1964)),
              !baseline.accepts(CGSize(width: 3024, height: 1890)),
              native.accepts(CGSize(width: 3024, height: 1890)),
              !native.accepts(CGSize(width: 3024, height: 1680)),
              !native.accepts(CGSize(width: 1920, height: 1080)) else { stop("Display setup self-test failed") }
        let base = ["present", "verify", "Playback", "arrival", "fixture"]
        let split = ["present", "bench", "Playback", "split-target", "fixture", "jitter", "14"]
        let minimum = ["present", "bench", "Playback", "minimum", "fixture", "paired", "13.5"]
        guard Renderer.coveredMS(1, 4, 2, 5) == 4000,
              Renderer.coveredMS(1, 2, 3, 4) == 2000,
              Renderer.coveredMS(2, 3, 1, 4) == 3000,
              Schedule.splitDuoTarget.early, Schedule.splitDuoTarget.timed, Schedule.splitDuoTarget.doubleBuffered,
              Schedule.splitDuo.early, Schedule.splitDuo.doubleBuffered,
              !Schedule.duo.early, Schedule.duo.doubleBuffered, Schedule.hint.requestsLink,
              Schedule.hint.minimumHz == 60, Schedule.hint120.minimumHz == 120,
              Schedule.hint120.requestsLink, !Schedule.hint120.timed, !Schedule.hint120.early,
              Schedule.arrival.displaySync, !Schedule.unsynced.displaySync, !Schedule.unsynced.doubleBuffered,
              !Schedule.unsyncedDuo.displaySync, Schedule.unsyncedDuo.doubleBuffered, !Schedule.unsynced.timed,
              Trial(["present", "verify", "Playback", "hint120", "fixture"])?.schedule == .hint120,
              !Schedule.arrival.requestsLink, Trial(minimum)?.minimumMS == 13.5, Trial(minimum)?.targetDelayMS == nil,
              Trial(base)?.profile == .steady, Trial(base)?.targetDelayMS == nil,
              let trial = Trial(split), trial.schedule.early, trial.schedule.timed,
              trial.targetDelayMS == 14, Trial(base + ["other"]) == nil,
              Trial(base + ["jitter", "nan"]) == nil, Trial(base + ["burst", "34"]) == nil else {
            stop("Trial parsing self-test failed")
        }
        guard Profile.steady60.deadlineNS(at: 2160) == 36_000_000_000,
              Profile.steady5994.deadlineNS(at: 2160) == 36_036_000_000,
              Profile.jitter60.microseconds(at: 120) == 1000,
              Profile.jitter5994.nominal(at: 120, anchoredAt: 120) == -0.001 else {
            stop("Source clock self-test failed")
        }
        for profile in [Profile.jitter60, .jitter5994] {
            let delays = (0..<60).map { Profile.jitter.microseconds(at: $0) }
            for start in stride(from: 0, to: 120 + profile.measuredCount, by: 60) {
                let group = (start..<start + 60).map { profile.microseconds(at: $0) }
                guard group.first == delays[start / 60 % 15], group.sorted() == delays.sorted(),
                      (start + 1...start + 60).allSatisfy({ profile.deadlineNS(at: $0) > profile.deadlineNS(at: $0 - 1) })
                else { stop("Jitter rotation self-test failed") }
            }
        }
        for profile in [Profile.steady, .jitter, .burst, .paired, .staggered] {
            let delays = (0..<120).map { profile.microseconds(at: $0) }
            guard profile.deadlineNS(at: 600) == 10_000_000_000,
                  (1...720).allSatisfy({ profile.deadlineNS(at: $0) > profile.deadlineNS(at: $0 - 1) }),
                  delays[0] == 0, delays.min() == 0,
                  delays.max() == (profile == .steady ? 0 : profile == .jitter ? 6000 : profile == .burst ? 14000 : 12000),
                  delays == (120..<240).map({ profile.microseconds(at: $0) }) else {
                stop("Input profile self-test failed")
            }
        }
    }
}
