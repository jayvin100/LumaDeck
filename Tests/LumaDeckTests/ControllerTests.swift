import CTransport
import GameController
import Synchronization
import XCTest
@testable import LumaDeck

final class ControllerTests: XCTestCase {
    func testDelayedCallbacksKeepShortPressAndReleaseInOrder() throws {
        let controller = GCController.withExtendedGamepad()
        let pad = try XCTUnwrap(controller.extendedGamepad)
        let events = Mutex<[LDInput]>([])
        let input = PadInput { event in events.withLock { $0.append(event) } }
        controller.handlerQueue = input.queue
        pad.buttonB.setValue(1)
        input.observe(pad, buttons: PadInput.buttons(for: pad), motion: nil)

        // Hold delivery until all controls have returned to rest. Re-reading
        // the live profile in these callbacks would miss the whole sequence.
        input.queue.suspend()
        pad.buttonA.setValue(1)
        pad.leftTrigger.setValue(0.5)
        pad.buttonA.setValue(0)
        pad.leftTrigger.setValue(0)
        pad.dpad.setValueForXAxis(-1, yAxis: 0)
        pad.dpad.setValueForXAxis(0, yAxis: 0)
        pad.buttonB.setValue(0)
        input.queue.resume()
        let drained = DispatchSemaphore(value: 0)
        input.queue.async { drained.signal() }
        XCTAssertEqual(drained.wait(timeout: .now() + 2), .success)
        let sent = events.withLock { $0 }
        XCTAssertEqual(sent.map(\.buttons), [2, 3, 3, 2, 2, 18, 2, 0])
        XCTAssertEqual(sent.map(\.l2), [0, 0, 128, 128, 0, 0, 0, 0])
    }

    func testRetiredAttachmentCannotOverwriteNeutralOrNextController() {
        let events = Mutex<[LDInput]>([])
        let send: @Sendable (LDInput) -> Void = { event in events.withLock { $0.append(event) } }
        let first = PadInput(send: send)
        first.update {
            $0.button(1, pressed: true)
            $0.trigger(right: true, value: 1)
            $0.touch(secondary: false, x: 1, y: 1)
        }
        first.queue.suspend()
        first.queue.async { first.update { $0.button(0, pressed: true) } }
        first.finish()
        first.finish()
        let second = PadInput(send: send)
        second.update { $0.button(2, pressed: true) }
        first.queue.resume()
        first.queue.sync {}
        let sent = events.withLock { $0 }
        XCTAssertEqual(sent.map(\.buttons), [2, 0, 4])
        XCTAssertEqual(sent.map(\.r2), [255, 0, 0])
        XCTAssertEqual(sent.map(\.touch0), [0, -1, -1])
    }

    func testIdleReleasesInputsWithNeutralOrientation() {
        let idle = PadState.neutral
        XCTAssertEqual(idle.buttons, 0)
        XCTAssertEqual(idle.touch0, -1)
        XCTAssertEqual(idle.touch1, -1)
        XCTAssertEqual([idle.lx, idle.ly, idle.rx, idle.ry], [0, 0, 0, 0])
        XCTAssertEqual([idle.l2, idle.r2], [0, 0])
        XCTAssertEqual([idle.accelX, idle.accelY, idle.accelZ], [0, 1, 0])
        XCTAssertEqual([idle.qx, idle.qy, idle.qz, idle.qw], [0, 0, 0, 1])
    }

    func testButtonsAnalogClampsInversionAndRelease() {
        var pad = PadState()
        pad.controls(lx: -2, ly: 1, rx: 1, ry: -1, l2: 0.5, r2: 2) { [0, 6, 12, 15].contains($0) }
        let first = pad.input
        XCTAssertEqual(first.buttons, 0x9041)
        XCTAssertEqual([first.lx, first.ly, first.rx, first.ry], [.min, .min, .max, .max])
        XCTAssertEqual([first.l2, first.r2], [128, 255])
        pad.controls(lx: .infinity, ly: .nan, rx: 0.5, ry: 0.5, l2: -1, r2: .nan) { _ in false }
        let second = pad.input
        XCTAssertEqual(second.buttons, 0)
        XCTAssertEqual([second.lx, second.ly, second.rx, second.ry], [0, 0, 16384, -16384])
        XCTAssertEqual([second.l2, second.r2], [0, 0])
    }

    func testTouchIdentityMotionAndLift() {
        var pad = PadState()
        pad.touch(secondary: false, x: -1, y: 1)
        pad.touch(secondary: true, x: 1, y: -1)
        let first = pad.input
        XCTAssertEqual([first.x0, first.y0, first.x1, first.y1], [0, 0, 1919, 1079])
        XCTAssertNotEqual(first.touch0, first.touch1)
        pad.touch(secondary: false, x: 0.5, y: 0)
        XCTAssertEqual(pad.input.touch0, first.touch0)
        XCTAssertEqual([pad.input.x0, pad.input.y0], [1439, 540])
        pad.touch(secondary: false, x: 0, y: 0)
        XCTAssertEqual(pad.input.touch0, -1)
        XCTAssertEqual(pad.input.touch1, first.touch1)
        pad.touch(secondary: false, x: 0.5, y: 0)
        XCTAssertNotEqual(pad.input.touch0, first.touch0)
        pad.touch(secondary: true, x: .nan, y: 0)
        XCTAssertEqual(pad.input.touch1, -1)
    }

    func testTouchIDsWrapWithoutCollidingWithAHeldFinger() {
        var pad = PadState()
        pad.touch(secondary: false, x: -1, y: 0)
        for _ in 0..<260 {
            pad.touch(secondary: true, x: 1, y: 0)
            XCTAssertGreaterThanOrEqual(pad.input.touch1, 0)
            XCTAssertNotEqual(pad.input.touch1, pad.input.touch0)
            pad.touch(secondary: true, x: 0, y: 0)
        }
    }

    func testMotionRangeAndOrientationFallback() {
        var pad = PadState()
        pad.motion(acceleration: SIMD3(0, -1, -8), rotation: SIMD3(0.5, 35, 2),
                   attitude: SIMD4(0, 2, 0, 0))
        let s = pad.input
        XCTAssertEqual([s.accelX, s.accelY, s.accelZ], [0, 1, 5])
        XCTAssertEqual([s.gyroX, s.gyroY, s.gyroZ], [0.5, 2, -30])
        XCTAssertEqual([s.qx, s.qy, s.qz, s.qw], [0, 0, -1, 0])
        for invalid: SIMD4<Double>? in [nil, .zero, SIMD4(repeating: .nan)] {
            pad.motion(acceleration: .zero, rotation: .zero, attitude: invalid)
            XCTAssertEqual([pad.input.qx, pad.input.qy, pad.input.qz, pad.input.qw], [0, 0, 0, 1])
        }
    }
}
