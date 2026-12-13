import CTransport
import XCTest
@testable import LumaDeck

final class InputQueueTests: XCTestCase {
    private func drain(_ queue: inout InputQueue) -> [LDInput] {
        var result: [LDInput] = []
        while let input = queue.take() { result.append(input) }
        return result
    }

    func testMotionBurstSchedulesOnceAndKeepsNewestSample() {
        var queue = InputQueue()
        var input = PadState.neutral
        for i in 0..<10_000 {
            input.lx = Int16(i)
            input.gyroX = Float(i) / 1000
            XCTAssertEqual(queue.enqueue(input), i == 0)
        }
        let sent = drain(&queue)
        XCTAssertEqual(sent.map(\.lx), [input.lx])
        XCTAssertEqual(sent.map(\.gyroX), [input.gyroX])
        XCTAssertFalse(queue.enqueue(input))
        XCTAssertNil(queue.take())
    }

    func testInputDuringLastSendUsesExistingDrainThenRearms() {
        var queue = InputQueue()
        var input = PadState.neutral
        XCTAssertTrue(queue.enqueue(input))
        XCTAssertNotNil(queue.take())
        input.accelZ = 0.25
        XCTAssertFalse(queue.enqueue(input))
        XCTAssertEqual(queue.take()?.accelZ, 0.25)
        XCTAssertNil(queue.take())
        input.qw = 0.5
        XCTAssertTrue(queue.enqueue(input))
        XCTAssertEqual(queue.take()?.qw, 0.5)
        XCTAssertNil(queue.take())
    }

    func testNeutralDuringSendSupersedesQueuedMotion() {
        var queue = InputQueue()
        var input = PadState.neutral
        input.buttons = 1
        XCTAssertTrue(queue.enqueue(input))
        XCTAssertEqual(queue.take()?.buttons, 1)
        input.gyroZ = 2
        XCTAssertFalse(queue.enqueue(input))
        XCTAssertFalse(queue.enqueue(PadState.neutral))
        let sent = drain(&queue)
        XCTAssertEqual(sent.map(\.buttons), [0])
        XCTAssertEqual(sent.map(\.gyroZ), [0])
    }

    func testMotionDoesNotEraseButtonOrTriggerChanges() {
        var queue = InputQueue()
        var input = PadState.neutral
        let steps: [(UInt32, UInt8, UInt8)] = [
            (8, 0, 0), (0, 0, 0), (0, 51, 0), (0, 102, 0), (0, 0, 0), (0, 0, 255), (0, 0, 0)
        ]
        for (buttons, left, right) in steps {
            (input.buttons, input.l2, input.r2) = (buttons, left, right)
            _ = queue.enqueue(input)
            input.gyroY += 1
            XCTAssertFalse(queue.enqueue(input))
        }
        let sent = drain(&queue)
        XCTAssertEqual(sent.map(\.buttons), steps.map { $0.0 })
        XCTAssertEqual(sent.map(\.l2), steps.map { $0.1 })
        XCTAssertEqual(sent.map(\.r2), steps.map { $0.2 })
        XCTAssertEqual(sent.map(\.gyroY), [1, 2, 3, 4, 5, 6, 7])
    }

    func testBothContactsKeepMotionLiftAndNewIdentity() {
        var queue = InputQueue()
        var pad = PadState()
        func touch(_ secondary: Bool, _ x: Float, _ y: Float) {
            pad.touch(secondary: secondary, x: x, y: y)
            _ = queue.enqueue(pad.input)
        }
        touch(false, -1, 1)
        touch(false, 1, 1)
        touch(true, 1, -1)
        touch(true, 1, 1)
        touch(false, 0, 0)
        touch(false, 1, 1)
        XCTAssertFalse(queue.enqueue(PadState.neutral))
        let sent = drain(&queue)
        XCTAssertEqual(sent.map(\.touch0), [0, 0, 0, 0, -1, 2, -1])
        XCTAssertEqual(sent.map(\.touch1), [-1, -1, 1, 1, 1, 1, -1])
        XCTAssertEqual(sent.prefix(2).map(\.x0), [0, 1919])
        XCTAssertEqual(sent.dropFirst(2).prefix(2).map(\.y1), [1079, 0])
    }

    func testOverflowDropsContinuousMovementBeforeButtonAndContactEdges() {
        var queue = InputQueue()
        var input = PadState.neutral
        input.buttons = 1
        XCTAssertTrue(queue.enqueue(input))
        input.buttons = 0
        XCTAssertFalse(queue.enqueue(input))
        input.touch0 = 0
        for value in 1...255 {
            input.x0 = UInt16(value)
            input.r2 = UInt8(value)
            XCTAssertFalse(queue.enqueue(input))
        }
        XCTAssertFalse(queue.enqueue(PadState.neutral))
        let sent = drain(&queue)
        XCTAssertEqual(sent.count, InputQueue.capacity)
        XCTAssertEqual(sent.prefix(2).map(\.buttons), [1, 0])
        XCTAssertEqual(sent.prefix(3).map(\.touch0), [-1, -1, 0])
        XCTAssertEqual(sent.suffix(2).map(\.r2), [255, 0])
        XCTAssertEqual(sent.suffix(2).map(\.touch0), [0, -1])
        XCTAssertEqual(sent.dropLast().last?.x0, 255)
    }

    func testOverflowRetainsMostRecentTransitionsAndFinalNeutral() {
        var queue = InputQueue()
        var input = PadState.neutral
        input.r2 = 255
        input.touch0 = 4
        input.rx = 100
        for i in 1...1000 {
            input.buttons = UInt32(i)
            XCTAssertEqual(queue.enqueue(input), i == 1)
        }
        XCTAssertFalse(queue.enqueue(PadState.neutral))
        let sent = drain(&queue)
        XCTAssertEqual(sent.count, InputQueue.capacity)
        XCTAssertEqual(sent.dropLast().map(\.buttons), (1002 - InputQueue.capacity...1000).map(UInt32.init))
        XCTAssertEqual(sent.last?.buttons, 0)
        XCTAssertEqual(sent.last?.r2, 0)
        XCTAssertEqual(sent.last?.touch0, -1)
        XCTAssertEqual(sent.last?.rx, 0)
    }
}
