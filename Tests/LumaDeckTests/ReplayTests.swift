import XCTest
@testable import LumaDeck

final class ReplayTests: XCTestCase {
    private let delimiter: [UInt8] = [0, 0, 0, 1, 70, 1, 16]
    private let sets: [UInt8] = [64, 66, 68].flatMap { [0, 0, 1, $0, 1, 128] }
    private let key: [UInt8] = [0, 0, 1, 38, 1, 128, 0, 0, 3, 1]
    private let predicted: [UInt8] = [0, 0, 1, 2, 1, 128]

    private func load(_ bytes: [UInt8]) throws -> Replay {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data(bytes).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        return try Replay(url: url)
    }

    func testMixedPrefixesAndMultipleSlicesStayInOrder() throws {
        let first = delimiter + sets + key + [0, 0, 1, 38, 1, 64]
        let second = Array(delimiter.dropFirst()) + predicted
        let player = try load(first + second)
        XCTAssertEqual(player.count, 2)
        let done = expectation(description: "drain")
        let frames = Frames()
        player.play(loop: false, submit: { buffer, time in
            XCTAssertFalse(Thread.isMainThread)
            XCTAssertGreaterThan(time, 0)
            frames.append(buffer)
            return true
        }, ended: {
            XCTAssertEqual(frames.contents, [first, second])
            done.fulfill()
        })
        wait(for: [done], timeout: 2)
    }

    func testLoopRestartsWithParameterSetsAndCancellationDrainsOnce() throws {
        let first = sets + delimiter + key
        let second = delimiter + predicted
        let player = try load(first + second)
        let done = expectation(description: "cancelled")
        done.assertForOverFulfill = true
        let frames = Frames()
        player.play(loop: true, submit: { buffer, _ in
            frames.append(buffer)
            if frames.contents.count >= 3 {
                player.cancel()
                player.cancel()
            }
            return true
        }, ended: {
            XCTAssertEqual(frames.contents, [first, second, first])
            done.fulfill()
        })
        wait(for: [done], timeout: 2)
    }

    func testCancelBeforePlayStillDrains() throws {
        let player = try load(delimiter + sets + key)
        let done = expectation(description: "cancelled")
        player.cancel()
        player.play(loop: true, submit: { _, _ in
            XCTFail("Submitted after cancellation")
            return false
        }, ended: { done.fulfill() })
        wait(for: [done], timeout: 2)
    }

    func testRejectedFrameStopsLoop() throws {
        let player = try load(delimiter + sets + key + delimiter + predicted)
        let done = expectation(description: "rejected")
        let frames = Frames()
        player.play(loop: true, submit: { buffer, _ in
            frames.append(buffer)
            return false
        }, ended: {
            XCTAssertEqual(frames.contents.count, 1)
            done.fulfill()
        })
        wait(for: [done], timeout: 2)
    }

    func testInvalidFixturesFailEarly() {
        let header = delimiter + sets
        XCTAssertThrowsError(try load([]))
        XCTAssertThrowsError(try load([0, 0, 1, 70]))
        XCTAssertThrowsError(try load(sets + key))
        XCTAssertThrowsError(try load(header + predicted))
        XCTAssertThrowsError(try load(header + key + predicted))
        XCTAssertThrowsError(try load(header + key + delimiter))
        XCTAssertThrowsError(try load(delimiter + key))
        XCTAssertThrowsError(try load(header + delimiter + key))
    }

    // Written and inspected exclusively on the replay queue.
    private final class Frames: @unchecked Sendable {
        private(set) var contents = [[UInt8]]()
        func append(_ buffer: UnsafeRawBufferPointer) { contents.append(Array(buffer)) }
    }
}
