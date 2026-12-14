import AppKit
import XCTest
@testable import LumaDeck

final class ApplicationTests: XCTestCase {
    @MainActor
    func testOfflineMenuStartsMeasurementAndExposesProgressWithoutOpeningWindow() throws {
        let app = NSApplication.shared
        let oldMenu = app.mainMenu
        defer { app.mainMenu = oldMenu }
        let shell = Shell()
        let video = try XCTUnwrap(app.mainMenu?.item(withTitle: "Video")?.submenu)
        let title = "Measure 60 Seconds of Playback"
        let item = try XCTUnwrap(video.item(withTitle: title))
        XCTAssertEqual(item.keyEquivalent, "b")
        XCTAssertEqual(item.keyEquivalentModifierMask, [.command])
        XCTAssertFalse(shell.validateMenuItem(item))
        shell.showVideo(fullscreen: false)
        XCTAssertTrue(shell.validateMenuItem(item))
        var started = false
        shell.onTrial = { [weak shell] in
            started = true
            shell?.trialBadge("Measuring · 60 s")
        }
        video.performActionForItem(at: video.index(of: item))
        XCTAssertTrue(started)
        XCTAssertEqual(item.title, "Measuring · 60 s")
        XCTAssertFalse(shell.validateMenuItem(item))
        for status in ["Saving results…", "Saved", "Could not save results"] {
            shell.trialBadge(status)
            XCTAssertEqual(item.title, status)
            XCTAssertFalse(shell.validateMenuItem(item))
        }
        shell.trialBadge(nil)
        XCTAssertEqual(item.title, title)
        XCTAssertTrue(shell.validateMenuItem(item))
    }

    func testLaunchModesFailClosedBeforePairing() {
        XCTAssertEqual(Launch([], allowMeasurement: false), .normal)
        XCTAssertEqual(Launch(["--offline"], allowMeasurement: false), .offline)
        XCTAssertEqual(Launch(["--verify-standby"], allowMeasurement: false), .standby)
        XCTAssertEqual(Launch(["--verify-wake-and-quit"], allowMeasurement: false), .wakeCheck)
        XCTAssertEqual(Launch(["--check-psn"], allowMeasurement: false), .checkPSN(renew: false))
        XCTAssertEqual(Launch(["--check-psn", "renew"], allowMeasurement: false), .checkPSN(renew: true))
        XCTAssertEqual(Launch(["--smoke", "test", "Playback"], allowMeasurement: false),
                       .replay("test", measure: false))
        let bench = ["--measure", "test", "Playback"]
        XCTAssertEqual(Launch(bench, allowMeasurement: true), .replay("test", measure: true))
        for bad in [["--verify-standby", "extra"], ["--offline", "--verify-wake-and-quit"],
                    ["--check-psn", "extra"], ["--check-psn", "renew", "extra"],
                    ["--verify-wake"], ["--smoke", "test", "Adaptive"], ["--unknown"], bench,
                    ["--smoke", "test", "Spatial"], ["--smoke", "test", "Advanced"],
                    ["--smoke", "test", "Direct"]] {
            XCTAssertNil(Launch(bad, allowMeasurement: false))
        }
    }

    func testCheckMustOwnWakeAndPresentOnTheSameAttempt() {
        XCTAssertTrue(WakeCheck.mayStartSession(validation: false, sentWake: false))
        XCTAssertFalse(WakeCheck.mayStartSession(validation: true, sentWake: false))
        XCTAssertTrue(WakeCheck.mayStartSession(validation: true, sentWake: true))
        var check = WakeCheck()
        check.connected(7, at: 10)
        XCTAssertFalse(check.ready(7, now: 23, lastPresentation: 22))
        check.woke(7)
        check.connected(7, at: 10)
        XCTAssertFalse(check.ready(7, now: 21, lastPresentation: 21))
        XCTAssertFalse(check.ready(7, now: 23, lastPresentation: nil))
        XCTAssertFalse(check.ready(7, now: 23, lastPresentation: 19))
        XCTAssertFalse(check.ready(8, now: 23, lastPresentation: 22))
        XCTAssertTrue(check.ready(7, now: 23, lastPresentation: 22))
        check.woke(8)
        XCTAssertFalse(check.ready(8, now: 23, lastPresentation: 22))
    }

    func testFirstDecoderCallbackAfterRestrictionNeedsFreshInput() {
        let first = FirstFrame()
        XCTAssertTrue(first.claim(arrival: 10))
        first.reset(since: .infinity)
        XCTAssertFalse(first.includes(10))
        XCTAssertFalse(first.claim(arrival: 15))
        first.reset(since: 20)
        XCTAssertFalse(first.claim(arrival: 19))
        XCTAssertTrue(first.claim(arrival: 21))
        XCTAssertFalse(first.claim(arrival: 22))
    }

    func testNoPresentationWhileDecodeContinuesAndWindowOcclusion() {
        var display = DisplayHealth()
        let metrics = Telemetry()
        metrics.reset(generation: 9, quality: .playback)
        display.reset(10)
        metrics.record(.decoded, sequence: 1, arrival: 10, generation: 9)
        metrics.record(.presented(at: 11), sequence: 1, arrival: 10, generation: 8)
        metrics.record(.skipped, sequence: 2, arrival: 11, generation: 9)
        XCTAssertNil(metrics.lastPresentation(generation: 9, since: 10))
        XCTAssertTrue(display.starved(22, visible: true, last: nil))
        XCTAssertFalse(display.starved(25, visible: false, last: nil))
        XCTAssertFalse(display.starved(35, visible: true, last: nil))
        metrics.record(.presented(at: 35), sequence: 3, arrival: 34, generation: 9)
        XCTAssertNil(metrics.lastPresentation(generation: 9, since: 35))
        let time = metrics.lastPresentation(generation: 9, since: display.since)
        XCTAssertEqual(time, 35)
        XCTAssertFalse(display.starved(38, visible: true, last: time))
        XCTAssertTrue(display.starved(47, visible: true, last: time))
    }

    func testFirstImageBeforeOrAfterLoginAndRestrictions() {
        XCTAssertEqual(VideoVisibility.resolve(online: false, replay: false, decoded: true, restricted: false), .waiting)
        XCTAssertEqual(VideoVisibility.resolve(online: true, replay: false, decoded: false, restricted: false), .waiting)
        XCTAssertEqual(VideoVisibility.resolve(online: true, replay: false, decoded: true, restricted: true), .restricted)
        XCTAssertEqual(VideoVisibility.resolve(online: true, replay: false, decoded: true, restricted: false), .visible)
        XCTAssertEqual(VideoVisibility.resolve(online: false, replay: true, decoded: true, restricted: false), .visible)
    }

    func testVideoPayloadRateAndReportedLossAreAttemptLocal() {
        let health = MediaHealth()
        health.video(5, bytes: 2_000_000, lost: 2, recovered: true)
        XCTAssertNil(health.videoSample(5.1).mbps)
        health.video(5.25, bytes: 3_000_000, lost: 0, recovered: false)
        let frame = health.videoSample(6)
        XCTAssertEqual(frame.mbps, 40)
        XCTAssertEqual(frame.lost, 2)
        XCTAssertEqual(frame.recovered, 1)
        XCTAssertEqual(health.videoSample(7).mbps, 0)
        XCTAssertEqual(MediaHealth().videoSample(7).lost, 0)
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

    func testOldPresentationCannotPolluteNewSession() throws {
        let t = Telemetry()
        t.reset(generation: 3, quality: .playback, rejectEarlier: true)
        t.record(.presented(at: 2), sequence: 1, arrival: 1, generation: 3)
        let result = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(t.report().utf8)) as? [String: Any])
        let counts = try XCTUnwrap(result["counts"] as? [String: Int])
        XCTAssertEqual(counts["presented"], 0)
    }
}
