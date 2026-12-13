import XCTest
@testable import LumaDeck

final class PlaybackTrialTests: XCTestCase {
    func testTracksOriginalArrivalAcrossBoundariesAndExcludesLateOrStaleInputs() throws {
        let t = Telemetry()
        t.reset(generation: 1, quality: .playback)
        t.beginTrial { 10 }
        t.record(.presented(at: 10.01), sequence: 1, arrival: 9.99, generation: 1)
        t.record(.received, sequence: 2, arrival: 10, generation: 0)
        for (i, arrival) in [10.0, 10.02, 69.99, 70.0].enumerated() {
            let n = UInt64(i + 2)
            for event: FrameEvent in [.received, .decoded, .submitted, .completed(gpuMS: 7),
                                      .presented(at: arrival + [0.01, 0.03, 0.021, 0.015][i])] {
                t.record(event, sequence: n, arrival: arrival, generation: 1)
            }
        }
        let w = try XCTUnwrap(t.finishTrial())
        XCTAssertEqual(w.counts.received, 3)
        XCTAssertEqual(w.counts.presented, 3)
        XCTAssertEqual(w.counts.withinOnePeriod, 1)
        XCTAssertEqual(w.counts.within25ms, 2)
        XCTAssertEqual(w.counts.withinTwoPeriods, 3)
        XCTAssertEqual(w.inputIntervalMS.count, 2)
        XCTAssertEqual(w.gpuMS.count, 3)
        XCTAssertNil(t.finishTrial())
        XCTAssertEqual(t.lastPresentation(generation: 1, since: 70), 70.015)
        t.beginTrial { 100 }
        t.reset(generation: 2, quality: .playback)
        XCTAssertNil(t.finishTrial())
    }

    func testFrameAlreadyInFlightAndLateCallbackDuringDrain() throws {
        let t = Telemetry()
        t.record(.received, sequence: 1, arrival: 7, generation: 0)
        XCTAssertEqual(t.beginTrial { 8 }, 8)
        t.record(.presented(at: 8.01), sequence: 1, arrival: 7, generation: 0)
        for event: FrameEvent in [.received, .decoded, .submitted, .completed(gpuMS: 4)] {
            t.record(event, sequence: 2, arrival: 67.99, generation: 0)
        }
        XCTAssertNil(t.finishTrial(requireSettled: true))
        t.record(.presented(at: 68.12), sequence: 2, arrival: 67.99, generation: 0)
        let result = try XCTUnwrap(t.finishTrial(requireSettled: true))
        XCTAssertEqual(result.counts.received, 1)
        XCTAssertEqual(result.counts.presented, 1)
        XCTAssertTrue(result.counts.settled)
    }

    func testOfflineReportIsSeparateAndHasNoMediaOrSequenceIdentifiers() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        var trial = PlaybackTrial(now: 10, attempt: nil)
        trial.sample(queued: 0, visible: false)
        let t = Telemetry()
        t.beginTrial { 10 }
        t.record(.received, sequence: 121, arrival: 15, generation: 0)
        let report = trial.report(now: 70.5, attempt: nil, video: try XCTUnwrap(t.finishTrial()))
        try report.save(in: folder)
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        XCTAssertEqual(names, ["LastReplay.json"])
        let bytes = try Data(contentsOf: folder.appendingPathComponent("LastReplay.json"))
        XCTAssertEqual(report.hiddenTicks, 1)
        XCTAssertFalse(report.live)
        let text = String(decoding: bytes, as: UTF8.self)
        for key in ["sequence", "generation", "host", "account", "credential", "registration", "address"] {
            XCTAssertFalse(text.contains(key))
        }
    }
}
