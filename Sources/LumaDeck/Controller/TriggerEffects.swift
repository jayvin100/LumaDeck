import CTransport
import GameController

/// The callback and these two decoded values own all data. They can cross the
/// session queue without borrowing the libchiaki event's lifetime.
struct TriggerEffects: Sendable {
    let left: TriggerEffect
    let right: TriggerEffect

    init(_ pair: LDTriggerEffects) {
        left = TriggerEffect(pair.left)
        right = TriggerEffect(pair.right)
    }
}

/// The pinned chiaki-ng client passes this mode and 10 parameters unchanged to
/// a DualSense. Zone and level layout from John Klein's published effect tables:
/// https://gist.github.com/Nielk1/6d54cc2c00d2201ccb8c2720ad7538db
/// Normalization targets Apple's public controller API:
/// https://developer.apple.com/documentation/gamecontroller/gcdualsenseadaptivetrigger
/// Hardware fidelity is unverified. Legacy, vendor and malformed modes always
/// clear the previous load. No raw HID reports are issued.
enum TriggerEffect: Equatable, Sendable {
    case off
    case feedback(zones: UInt16, levels: UInt32)
    case vibration(zones: UInt16, levels: UInt32, frequency: Float)
    case release(start: Float, end: Float, strength: Float)

    init(_ trigger: LDTrigger) {
        let p = trigger.parameters
        let mask = UInt16(p.0) | (UInt16(p.1) << 8)
        let levels = UInt32(p.2) | (UInt32(p.3) << 8) | (UInt32(p.4) << 16) | (UInt32(p.5) << 24)
        self = .off
        guard mask > 0, mask <= 0x3ff, levels < (1 << 30), p.6 == 0, p.7 == 0, p.9 == 0 else { return }
        switch trigger.mode {
        case 0x21 where p.8 == 0:
            self = .feedback(zones: mask, levels: levels)
        case 0x26 where p.8 > 0:
            self = .vibration(zones: mask, levels: levels, frequency: Float(p.8) / 255)
        case 0x25 where p.8 == 0 && levels < 8 && mask.nonzeroBitCount == 2:
            let start = mask.trailingZeroBitCount
            let end = UInt16.bitWidth - mask.leadingZeroBitCount - 1
            guard start >= 2, end <= 8 else { return }
            self = .release(start: Float(start) / 9, end: Float(end) / 9, strength: Float(levels + 1) / 8)
        default:
            break // Includes the explicit 0x05 off mode.
        }
    }

    /// Inactive zones exert no force. Active three-bit codes 0...7 mean 1...8.
    static func level(_ index: Int, zones: UInt16, levels: UInt32) -> Float {
        guard zones & (1 << index) != 0 else { return 0 }
        return Float(((levels >> (index * 3)) & 7) + 1) / 8
    }

    @MainActor func apply(to trigger: GCDualSenseAdaptiveTrigger) {
        switch self {
        case .off:
            trigger.setModeOff()
        case .release(let start, let end, let strength):
            trigger.setModeWeaponWithStartPosition(start, endPosition: end, resistiveStrength: strength)
        case .feedback(let zones, let levels), .vibration(let zones, let levels, _):
            func value(_ i: Int) -> Float { Self.level(i, zones: zones, levels: levels) }
            let values = (value(0), value(1), value(2), value(3), value(4),
                          value(5), value(6), value(7), value(8), value(9))
            if case .vibration(_, _, let frequency) = self {
                trigger.setModeVibration(amplitudes: .init(values: values), frequency: frequency)
            } else {
                trigger.setModeFeedback(resistiveStrengths: .init(values: values))
            }
        }
    }
}
