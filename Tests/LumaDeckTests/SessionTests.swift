import XCTest
@testable import LumaDeck

final class SessionTests: XCTestCase {
    private func started(connected: Bool = true) -> SessionMachine {
        var session = SessionMachine()
        XCTAssertFalse(session.isBusy)
        XCTAssertEqual(session.accept(.connect), [.start(1, allowWake: true)])
        XCTAssertEqual(session.generation, 1)
        XCTAssertTrue(session.isBusy)
        XCTAssertFalse(session.isConnected)
        if connected {
            XCTAssertEqual(session.accept(.connected(1)), [])
            XCTAssertTrue(session.isConnected)
        }
        return session
    }

    func testExplicitConnectedQuitRestsOnceAndWaitsForJoin() {
        var session = started()
        XCTAssertEqual(session.accept(.quit), [.stop(1, rest: true)])
        XCTAssertFalse(session.isConnected)
        XCTAssertTrue(session.isBusy)
        for event: SessionMachine.Event in [.quit, .sleep, .disconnect, .terminate, .lost(1, retryable: true)] {
            XCTAssertEqual(session.accept(event), [])
        }
        XCTAssertEqual(session.accept(.stopped(1)), [.exit])
        XCTAssertFalse(session.isBusy)
        for event: SessionMachine.Event in [.stopped(1), .quit, .terminate, .wake, .connect] {
            XCTAssertEqual(session.accept(event), [])
        }
    }

    func testOtherShutdownPathsNeverRequestRest() {
        for event: SessionMachine.Event in [.terminate, .disconnect, .sleep, .lost(1, retryable: true)] {
            var session = started()
            XCTAssertEqual(session.accept(event), [.stop(1, rest: false)])
            XCTAssertEqual(session.accept(.quit), [])
            XCTAssertEqual(session.accept(.stopped(1)), [.exit])
        }
        var starting = started(connected: false)
        XCTAssertEqual(starting.accept(.quit), [.stop(1, rest: false)])
        XCTAssertEqual(starting.accept(.connected(1)), [])
        XCTAssertEqual(starting.accept(.stopped(1)), [.exit])
    }

    func testRetireBeforeRetryAndIgnoreLateCallbacks() {
        var session = started()
        XCTAssertEqual(session.accept(.lost(1, retryable: true)), [.stop(1, rest: false)])
        for event: SessionMachine.Event in [.connect, .retry(1), .connected(1), .stopped(0), .lost(1, retryable: true)] {
            XCTAssertEqual(session.accept(event), [])
        }
        XCTAssertEqual(session.accept(.stopped(1)), [.schedule(1, seconds: 1)])
        XCTAssertTrue(session.isBusy)
        XCTAssertEqual(session.accept(.retry(1)), [.start(2, allowWake: false)])
        for event: SessionMachine.Event in [.retry(1), .connected(1), .lost(1, retryable: true), .stopped(1)] {
            XCTAssertEqual(session.accept(event), [])
        }
        XCTAssertFalse(session.isConnected)
        XCTAssertEqual(session.accept(.connected(2)), [])
        XCTAssertTrue(session.isConnected)
        XCTAssertEqual(session.accept(.disconnect), [.stop(2, rest: false)])
        XCTAssertEqual(session.accept(.stopped(2)), [])
        XCTAssertFalse(session.isBusy)
    }

    func testFailingOrFlappingSessionExhaustsRetryBudget() {
        var session = started(connected: false)
        for delay: Double in [1, 2, 4, 8, 12] {
            let id = session.generation
            XCTAssertEqual(session.accept(.lost(id, retryable: true)), [.stop(id, rest: false)])
            XCTAssertEqual(session.accept(.stopped(id)), [.schedule(id, seconds: delay)])
            XCTAssertEqual(session.accept(.retry(id)), [.start(id + 1, allowWake: false)])
            XCTAssertEqual(session.accept(.connected(id + 1)), [])
        }
        XCTAssertEqual(session.accept(.lost(6, retryable: true)), [.stop(6, rest: false)])
        XCTAssertEqual(session.accept(.stopped(6)), [])
        XCTAssertFalse(session.isBusy)
        XCTAssertEqual(session.accept(.connect), [.start(7, allowWake: true)])
        XCTAssertEqual(session.accept(.lost(7, retryable: true)), [.stop(7, rest: false)])
        XCTAssertEqual(session.accept(.stopped(7)), [.schedule(7, seconds: 1)])
    }

    func testSixIsolatedLossesAfterSustainedPlaybackRetryWithoutWake() {
        var session = started()
        for _ in 1...6 {
            let id = session.generation
            for second in 0...600 {
                let time = Double(id) * 1000 + Double(second)
                XCTAssertEqual(session.accept(.playback(id, lastPresented: time)), [])
            }
            XCTAssertEqual(session.accept(.lost(id, retryable: true)), [.stop(id, rest: false)])
            XCTAssertEqual(session.accept(.stopped(id)), [.schedule(id, seconds: 1)])
            XCTAssertEqual(session.accept(.retry(id)), [.start(id + 1, allowWake: false)])
            XCTAssertEqual(session.accept(.connected(id + 1)), [])
        }
        XCTAssertEqual(session.accept(.disconnect), [.stop(7, rest: false)])
        XCTAssertEqual(session.accept(.stopped(7)), [])
    }

    func testShortInterruptedAndStalePlaybackCannotReplenishRetries() {
        var session = started()
        for delay: Double in [1, 2, 4, 8, 12] {
            let id = session.generation
            XCTAssertEqual(session.accept(.lost(id, retryable: true)), [.stop(id, rest: false)])
            XCTAssertEqual(session.accept(.stopped(id)), [.schedule(id, seconds: delay)])
            XCTAssertEqual(session.accept(.retry(id)), [.start(id + 1, allowWake: false)])
            XCTAssertEqual(session.accept(.connected(id + 1)), [])
            let base = Double(id) * 1000
            for second in 0..<599 {
                _ = session.accept(.playback(id + 1, lastPresented: base + Double(second)))
            }
            _ = session.accept(.playback(id + 1, lastPresented: base + 598))
            _ = session.accept(.playback(id, lastPresented: base + 600))
            _ = session.accept(.playback(id + 1, lastPresented: nil))
            _ = session.accept(.playback(id + 1, lastPresented: base + 600))
            _ = session.accept(.playback(id + 1, lastPresented: base + 1200))
        }
        XCTAssertEqual(session.accept(.lost(6, retryable: true)), [.stop(6, rest: false)])
        XCTAssertEqual(session.accept(.stopped(6)), [])
        XCTAssertFalse(session.isBusy)
    }

    func testPermanentStartFailureDoesNotRetry() {
        var session = started(connected: false)
        XCTAssertEqual(session.accept(.lost(1, retryable: false)), [.stop(1, rest: false)])
        XCTAssertEqual(session.accept(.stopped(1)), [])
        XCTAssertFalse(session.isBusy)
        XCTAssertEqual(session.accept(.retry(1)), [])
        XCTAssertEqual(session.accept(.quit), [.exit])
    }

    func testSleepOrDisconnectCancelsRetriesDuringAndAfterJoin() {
        for event: SessionMachine.Event in [.sleep, .disconnect] {
            for joined in [false, true] {
                var session = started()
                XCTAssertEqual(session.accept(.lost(1, retryable: true)), [.stop(1, rest: false)])
                if joined {
                    XCTAssertEqual(session.accept(.stopped(1)), [.schedule(1, seconds: 1)])
                }
                XCTAssertEqual(session.accept(event), [])
                if !joined { XCTAssertEqual(session.accept(.stopped(1)), []) }
                XCTAssertFalse(session.isBusy)
                if case .sleep = event { XCTAssertEqual(session.accept(.connect), []) }
                XCTAssertEqual(session.accept(.wake), [])
                XCTAssertEqual(session.accept(.retry(1)), [])
                XCTAssertEqual(session.accept(.connect), [.start(2, allowWake: true)])
            }
        }
    }

    func testQuitWhileWaitingIsImmediate() {
        var session = started()
        XCTAssertEqual(session.accept(.lost(1, retryable: true)), [.stop(1, rest: false)])
        XCTAssertEqual(session.accept(.stopped(1)), [.schedule(1, seconds: 1)])
        XCTAssertEqual(session.accept(.quit), [.exit])
        XCTAssertEqual(session.accept(.retry(1)), [])
        XCTAssertFalse(session.isBusy)
    }
}
