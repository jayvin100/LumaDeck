import XCTest
@testable import LumaDeck

final class ApplicationTests: XCTestCase {
    func testFirstImageBeforeOrAfterLoginAndRestrictions() {
        XCTAssertEqual(VideoVisibility.resolve(online: false, replay: false, decoded: true, restricted: false), .waiting)
        XCTAssertEqual(VideoVisibility.resolve(online: true, replay: false, decoded: false, restricted: false), .waiting)
        XCTAssertEqual(VideoVisibility.resolve(online: true, replay: false, decoded: true, restricted: true), .restricted)
        XCTAssertEqual(VideoVisibility.resolve(online: true, replay: false, decoded: true, restricted: false), .visible)
        XCTAssertEqual(VideoVisibility.resolve(online: false, replay: true, decoded: true, restricted: false), .visible)
    }

    func testMediaSilenceAndAudioWithoutVideo() {
        let health = MediaHealth()
        XCTAssertFalse(health.stale(55))
        health.reset(55)
        XCTAssertFalse(health.stale(62))
        XCTAssertTrue(health.stale(63))
        health.touch(66)
        XCTAssertFalse(health.stale(67))
        XCTAssertTrue(health.frozen(67))
        health.picture(68)
        XCTAssertFalse(health.frozen(69))
        let newSession = MediaHealth()
        newSession.reset(100)
        health.touch(110)
        XCTAssertTrue(newSession.stale(110))
    }

    func testNoCreditForPendingFrames() {
        var c = ["submitted": 8, "completed": 8, "decoded": 10, "presented": 6, "skipped": 1, "replaced": 2]
        XCTAssertFalse(Application.settled(c, expected: 10))
        c["presented"] = 7
        XCTAssertTrue(Application.settled(c, expected: 10))
        c["completed"] = 7
        XCTAssertFalse(Application.settled(c, expected: 10))
    }

    func testPairCancelAndValidationBeforeNetwork() {
        let flag = PairCancellation()
        flag.cancel()
        XCTAssertTrue(flag.cancelled)
        XCTAssertThrowsError(try Pairing.link(host: "", account: "", code: "", cancellation: flag))
    }

    func testOldPresentationCannotPolluteChangedQuality() throws {
        let t = Telemetry()
        t.reset(generation: 3, quality: .advanced, rejectEarlier: true)
        t.record(.presented(at: 2), sequence: 1, arrival: 1, generation: 3)
        let result = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(t.report().utf8)) as? [String: Any])
        let counts = try XCTUnwrap(result["counts"] as? [String: Int])
        XCTAssertEqual(counts["presented"], 0)
    }
}
