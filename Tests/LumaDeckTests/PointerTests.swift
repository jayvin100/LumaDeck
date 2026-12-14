import XCTest
@testable import LumaDeck

final class PointerTests: XCTestCase {
    func testPointerRestsAfterTheDelayFromItsLastMove() throws {
        var rest = PointerRest()
        XCTAssertNil(rest.remaining(at: 10))
        rest.moved(at: 10)
        XCTAssertEqual(try XCTUnwrap(rest.remaining(at: 10.5)), PointerRest.delay - 0.5, accuracy: 1e-9)
        rest.moved(at: 11)
        XCTAssertEqual(try XCTUnwrap(rest.remaining(at: 11.5)), PointerRest.delay - 0.5, accuracy: 1e-9)
        XCTAssertEqual(rest.remaining(at: 11 + PointerRest.delay + 1), 0)
        rest.clear()
        XCTAssertNil(rest.remaining(at: 20))
    }

    func testDisplaySamplesCountTicksWithAVisiblePointer() {
        var samples = DisplaySamples()
        var sample = DisplaySample(visible: true, fullscreen: true, active: true, key: true,
                                   transitioning: false, overlay: false, badge: false,
                                   lowPower: false, hdr: true, headroom: 2)
        samples.add(sample)
        sample.pointer = true
        samples.add(sample)
        samples.add(sample)
        XCTAssertEqual(samples.ticks, 3)
        XCTAssertEqual(samples.pointer, 2)
    }
}
