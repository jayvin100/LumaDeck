import CTransport
import XCTest
@testable import LumaDeck

final class TriggerTests: XCTestCase {
    func testPairOwnsBothChannelsAndDecodesLittleEndianZones() {
        var raw = LDTriggerEffects()
        // Positions 0, 2 and 9. The code in position 2 crosses a byte boundary.
        raw.left.mode = 0x21
        raw.left.parameters = (0x05, 0x02, 0x40, 0x01, 0, 0x38, 0, 0, 0, 0)
        raw.right.mode = 0x26
        raw.right.parameters = (0xff, 3, 0xff, 0xff, 0xff, 0x3f, 0, 0, 127, 0)
        let effects = TriggerEffects(raw)
        raw = LDTriggerEffects()
        XCTAssertEqual(effects.left, .feedback(zones: 0x205, levels: 0x38000140))
        XCTAssertEqual(effects.right, .vibration(zones: 0x3ff, levels: 0x3fffffff, frequency: 127.0 / 255))
        let values = (0..<10).map { TriggerEffect.level($0, zones: 0x205, levels: 0x38000140) }
        XCTAssertEqual(values, [0.125, 0, 0.75, 0, 0, 0, 0, 0, 0, 1])
        XCTAssertEqual(TriggerEffect.level(1, zones: 1, levels: 0x3fffffff), 0)
    }

    func testReleaseRequiresExactlyTwoPositionsInRange() {
        var raw = LDTrigger()
        raw.mode = 0x25
        raw.parameters = (4, 1, 7, 0, 0, 0, 0, 0, 0, 0)
        XCTAssertEqual(TriggerEffect(raw), .release(start: 2.0 / 9, end: 8.0 / 9, strength: 1))
        raw.parameters.2 = 8
        XCTAssertEqual(TriggerEffect(raw), .off)
        raw.parameters.2 = 0
        for invalidMask: UInt16 in [0, 4, 0x102, 0x204, 0x10c] {
            raw.parameters.0 = UInt8(truncatingIfNeeded: invalidMask)
            raw.parameters.1 = UInt8(invalidMask >> 8)
            XCTAssertEqual(TriggerEffect(raw), .off)
        }
    }

    func testUnsupportedOrMalformedEffectsClearPreviousLoad() {
        var raw = LDTrigger()
        raw.parameters = (1, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        for mode: UInt8 in [0x05, 0x01, 0xff, 0x26] {
            raw.mode = mode
            XCTAssertEqual(TriggerEffect(raw), .off) // Includes vibration with zero frequency.
        }
        raw.mode = 0x21
        raw.parameters.1 = 4
        XCTAssertEqual(TriggerEffect(raw), .off)
        raw.parameters.1 = 0
        raw.parameters.5 = 0x40
        XCTAssertEqual(TriggerEffect(raw), .off)
        raw.parameters.5 = 0
        raw.parameters.8 = 1
        XCTAssertEqual(TriggerEffect(raw), .off)
        raw.parameters.8 = 0
        raw.parameters.9 = 1
        XCTAssertEqual(TriggerEffect(raw), .off)
    }
}
