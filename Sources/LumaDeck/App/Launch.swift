import Foundation

/// Only an ordinary start may load a pairing and automatically connect.
/// Diagnostic requests are mutually exclusive, even when misspelled.
enum Launch: Equatable {
    case normal, offline, standby, wakeCheck, importAway, checkRouter
    /// Console-free. Tests the stored PSN sign-in against PlayStation only.
    case checkPSN(renew: Bool)
    case replay(String, measure: Bool)

    init?(_ arguments: [String], allowMeasurement: Bool) {
        switch arguments {
        case []: self = .normal
        case ["--import-away"]: self = .importAway
        case ["--check-router"]: self = .checkRouter
        case ["--check-psn"]: self = .checkPSN(renew: false)
        case ["--check-psn", "renew"]: self = .checkPSN(renew: true)
        case ["--offline"]: self = .offline
        case ["--verify-standby"]: self = .standby
        case ["--verify-wake-and-quit"]: self = .wakeCheck
        default:
            guard arguments.count == 3, !arguments[1].isEmpty, !arguments[1].hasPrefix("-"),
                  arguments[0] == "--smoke" || (arguments[0] == "--measure" && allowMeasurement),
                  arguments[2] == Quality.playback.rawValue else { return nil }
            self = .replay(arguments[1], measure: arguments[0] == "--measure")
        }
    }
}

/// A validation run has one chance to wake a matching standby console.
/// Cancellation, loss and a new attempt all discard the previous evidence.
struct WakeCheck {
    private var owner: UInt64?
    private var started: Double?

    static func mayStartSession(validation: Bool, sentWake: Bool) -> Bool {
        !validation || sentWake
    }

    mutating func woke(_ id: UInt64) { owner = id; started = nil }

    mutating func connected(_ id: UInt64, at time: Double) {
        if owner == id { started = time }
    }

    func ready(_ id: UInt64, now: Double, lastPresentation: Double?) -> Bool {
        guard owner == id, let started, now - started >= 12, let lastPresentation,
              lastPresentation >= started, lastPresentation <= now else { return false }
        return now - lastPresentation < 2
    }
}
