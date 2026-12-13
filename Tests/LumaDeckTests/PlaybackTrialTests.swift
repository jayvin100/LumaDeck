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

    func testInputBurstAndReplacementAttribution() throws {
        let t = Telemetry()
        t.beginTrial { 20 }
        for (i, arrival) in [20.0, 20.028, 20.033].enumerated() {
            t.record(.received, sequence: UInt64(i), arrival: arrival, generation: 0)
            t.record(.decoded, sequence: UInt64(i), arrival: arrival, generation: 0)
            t.record(i == 1 ? .replacedAfterWait(waitMS: 17.25) : .replaced, sequence: UInt64(i), arrival: arrival, generation: 0)
        }
        let window = try XCTUnwrap(t.finishTrial(requireSettled: true))
        XCTAssertEqual(window.counts.inputGapsOver25ms, 1)
        XCTAssertEqual(window.counts.inputPairsUnder8ms, 1)
        XCTAssertEqual(window.counts.replaced, 3)
        XCTAssertEqual(window.counts.replacedAfterWait, 1)
        XCTAssertEqual(window.replacedDrawableWaitMS.count, 1)
        XCTAssertEqual(window.replacedDrawableWaitMS.mean, 17.25)
        XCTAssertEqual(window.drawableWaitMS.count, 0)
        XCTAssertEqual(window.gpuEndToDisplayMS.count, 0)

        let health = MediaHealth()
        health.audio(100)
        health.audio(100.01)
        health.audio(100.038)
        health.audio(100.039)
        XCTAssertEqual(health.audioArrivalGaps, 1)
    }

    func testPendingFrameSettlesAsCancelledAfterFreeze() throws {
        let t = Telemetry()
        _ = t.openSection { 10 }
        t.record(.received, sequence: 1, arrival: 10.01, generation: 0)
        t.record(.decoded, sequence: 1, arrival: 10.01, generation: 0)
        _ = t.freezeRecording { 10.02 }
        XCTAssertFalse(t.recordingSettled)
        t.record(.cancelled, sequence: 1, arrival: 10.01, generation: 0)
        XCTAssertTrue(t.recordingSettled)
        let counts = try XCTUnwrap(t.closeSection()).counts
        XCTAssertEqual(counts.cancelled, 1)
        XCTAssertEqual(counts.replaced, 0)
        XCTAssertEqual(counts.presented, 0)
    }

    func testHandoffCountsNoSecondDrawableWait() throws {
        let telemetry = Telemetry()
        telemetry.beginTrial { 20 }
        telemetry.record(.replacedAfterWait(waitMS: 18), sequence: 1, arrival: 20, generation: 0)
        telemetry.record(.completed(gpuMS: 6, waitMS: 0), sequence: 2, arrival: 20.015, generation: 0)
        telemetry.record(.completed(gpuMS: 6, waitMS: 2), sequence: 3, arrival: 20.032, generation: 0)
        let window = try XCTUnwrap(telemetry.finishTrial())
        XCTAssertEqual(window.replacedDrawableWaitMS.mean, 18)
        XCTAssertEqual(window.drawableWaitMS.count, 2)
        XCTAssertEqual(window.drawableWaitMS.p50, 0)
        XCTAssertEqual(window.drawableWaitMS.mean, 1)
        XCTAssertEqual(window.drawableWaitMS.p95, 2)
    }

    func testPresentationAndGPUCompletionMatchInEitherOrderAndNeverAcrossSlots() throws {
        let t = Telemetry()
        t.beginTrial { 10 }
        func record(_ event: FrameEvent, _ source: UInt64) {
            t.record(event, sequence: source, arrival: 10, generation: 0)
        }
        record(.completed(gpuMS: 8, waitMS: 0.25, gpuEnd: 10.010), 1)
        record(.presented(at: 10.016), 1)
        record(.presented(at: 10.032), 2)
        record(.completed(gpuMS: 8, waitMS: 0.5, gpuEnd: 10.024), 2)
        record(.completed(gpuMS: 8, waitMS: 0.75, gpuEnd: 10.042), 3)
        record(.presented(at: 10.064), 19) // same storage slot, different source
        let w = try XCTUnwrap(t.finishTrial())
        XCTAssertEqual(w.drawableWaitMS.count, 3)
        XCTAssertEqual(w.drawableWaitMS.mean, 0.5)
        XCTAssertEqual(w.gpuEndToDisplayMS.count, 2)
        XCTAssertEqual(try XCTUnwrap(w.gpuEndToDisplayMS.mean), 7, accuracy: 0.0001)
        t.beginTrial { 11 }
        t.record(.presented(at: 11.01), sequence: 3, arrival: 11, generation: 0)
        XCTAssertEqual(t.finishTrial()?.gpuEndToDisplayMS.count, 0)
    }

    func testGridRetainsBothSidesOfThe25msBoundaryAndCountsLongStalls() throws {
        let t = Telemetry()
        t.beginTrial { 10 }
        var time = 11.0
        for (i, ms) in [0.0, 8.3, 16.7, 24.99, 25.01, 27, 33.4, 50, 1].enumerated() {
            time += ms / 1000
            let n = UInt64(i + 1)
            let completed = FrameEvent.completed(gpuMS: 3, gpuEnd: time - 0.02505)
            let presented = FrameEvent.presented(at: time)
            for event in i.isMultiple(of: 2) ? [completed, presented] : [presented, completed] {
                t.record(event, sequence: n, arrival: 10.0 + Double(n) / 60, generation: 0)
            }
        }
        let window = try XCTUnwrap(t.finishTrial())
        let g = window.displayGrid120Hz
        XCTAssertEqual([g.one, g.two, g.three, g.four, g.fiveOrMore, g.offGrid], [1, 1, 2, 1, 1, 2])
        XCTAssertEqual(g.count, window.presentationIntervalMS.count)
        XCTAssertEqual(g.over26ms, 3)
        XCTAssertEqual(window.counts.gapsOver25ms, 4)
        XCTAssertEqual(window.postGPUGrid120Hz.three, 9)
        XCTAssertEqual(window.postGPUGrid120Hz.count, window.gpuEndToDisplayMS.count)
        var invalid = Grid120Hz()
        for value in [0, -1, Double.nan, .infinity, 86_400_000] { invalid.add(value) }
        XCTAssertEqual(invalid.count, 0)
    }

    func testSpacingComparesOnlyContiguousDisplayedSourcePairs() throws {
        let t = Telemetry()
        t.beginTrial { 10 }
        func shown(_ n: UInt64, _ arrival: Double, _ display: Double) {
            t.record(.presented(at: 10 + display), sequence: n, arrival: 10 + arrival, generation: 0)
        }
        shown(1, 0.000, 0.015)
        shown(2, 0.016, 0.044) // regular input, long display gap
        shown(3, 0.047, 0.077) // both long
        shown(4, 0.075, 0.094) // only input long
        shown(6, 0.110, 0.135) // missing source
        shown(7, 0.115, 0.151) // short input
        shown(9, 0.145, 0.182)
        shown(8, 0.130, 0.170) // callback out of order
        shown(10, 0.161, 0.210) // previous callback must break the pair
        shown(11, 0.178, 0.225)
        let counts = try XCTUnwrap(t.finishTrial()).counts
        XCTAssertEqual(counts.adjacentPairs, 5)
        XCTAssertEqual(counts.adjacentInputGaps, 2)
        XCTAssertEqual(counts.adjacentDisplayGaps, 2)
        XCTAssertEqual(counts.adjacentBothGaps, 1)
        XCTAssertEqual(counts.regularInputPairs, 2)
        XCTAssertEqual(counts.displayGapsWithRegularInput, 1)
        XCTAssertEqual(counts.outOfOrderPresentation, 1)
    }

    func testOverlappingTransportPausesArePairedOnceInEitherOrder() {
        var p = MediaPauses()
        for (isVideo, time) in [(true, 0.0), (false, 0.01), (true, 0.080), (false, 0.095),
                                (false, 0.200), (true, 0.212)] {
            p.observe(video: isVideo, at: time)
        }
        XCTAssertEqual(p.paired, 2)
        // The next long pauses overlap by less than 20 ms.
        p.observe(video: false, at: 0.23)
        p.observe(video: false, at: 0.26)
        p.observe(video: false, at: 0.31)
        p.observe(video: true, at: 0.27)
        XCTAssertEqual(p.paired, 2)
        let health = MediaHealth()
        health.audioIssue(concealed: true, missing: false)
        health.audioIssue(concealed: true, missing: true)
        health.audioIssue(concealed: false, missing: true)
        XCTAssertEqual(health.audioIssues.concealments, 2)
        XCTAssertEqual(health.audioIssues.decoderMisses, 2)
        XCTAssertEqual(health.audioCallbacks, 0)
    }

    func testVideoWorkDuringAudioGapsUsesOnlyTheCurrentIntervalAndSection() throws {
        let health = MediaHealth()
        let decoder = VideoDecoder(generation: 1, measure: { _, _, _, _ in }, output: { _ in }, failure: { _ in })
        let attempt = Attempt(id: 1, health: health, decoder: decoder) { _ in }
        health.videoHandled(start: 9.9, end: 9.95, admissionWait: 0.01)
        let trial = PlaybackTrial(now: 10, attempt: attempt)
        health.audio(10)
        health.videoHandled(start: 10.001, end: 10.022, admissionWait: 0.015)
        health.audio(10.034)
        health.audio(10.069) // No video work between these packets.
        health.videoHandled(start: 10.070, end: 10.071, admissionWait: 0)
        health.audio(10.078)
        health.videoHandled(start: 10.080, end: 10.089, admissionWait: 0)
        health.videoHandled(start: 10.090, end: 10.099, admissionWait: 0)
        health.audio(10.108)
        let t = Telemetry()
        t.beginTrial { 10 }
        let report = trial.report(now: 70, attempt: attempt, video: try XCTUnwrap(t.finishTrial()))
        let work = try XCTUnwrap(report.receiveWork)
        XCTAssertEqual(work.callbacks, 4)
        XCTAssertEqual(work.over4ms, 3)
        XCTAssertEqual(work.overOneFrame, 1)
        XCTAssertEqual(work.admissionWaits, 1)
        XCTAssertEqual(work.admissionWaitMS, 15, accuracy: 0.0001)
        XCTAssertEqual(work.callbackMS, 40, accuracy: 0.0001)
        XCTAssertEqual(work.audioGapsHalfOccupied, 2)
        XCTAssertEqual(report.audioArrivalGapsOver25ms, 3)
    }

    func testFailedRepairsCountWithoutWaitingForAnotherVideoSample() throws {
        let health = MediaHealth()
        let decoder = VideoDecoder(generation: 1, measure: { _, _, _, _ in }, output: { _ in }, failure: { _ in })
        let attempt = Attempt(id: 1, health: health, decoder: decoder) { _ in }
        health.videoFECFailure()
        let trial = PlaybackTrial(now: 10, attempt: attempt)
        let t = Telemetry()
        t.beginTrial { 10 }
        health.videoFECFailure()
        health.videoFECFailure()
        let report = trial.report(now: 70, attempt: attempt, video: try XCTUnwrap(t.finishTrial()))
        XCTAssertEqual(report.videoFECFailures, 2)
        XCTAssertEqual(report.lost, 0)
        XCTAssertEqual(report.recovered, 0)
        XCTAssertEqual(report.video.counts.received, 0)
    }

    func testRateSamplesExcludePartialTicksAndDrain() throws {
        var trial = PlaybackTrial(now: 10, attempt: nil)
        trial.sampleRate(now: 10.1, bytes: 450_000)
        trial.sampleRate(now: 11, bytes: 500_000)
        trial.sampleRate(now: 11.75, bytes: 1_250_000)
        trial.sampleRate(now: 69.5, bytes: 1_300_000)
        trial.sampleRate(now: 70.5, bytes: 9_300_000)
        let t = Telemetry()
        t.beginTrial { 10 }
        let report = trial.report(now: 70.5, attempt: nil, video: try XCTUnwrap(t.finishTrial()))
        XCTAssertEqual(report.bitrateSamples, 2)
        XCTAssertEqual(report.minSampleMbps, 4)
        XCTAssertEqual(report.maxSampleMbps, 8)
    }

    func testFiveNewestLiveMinutesSurviveMultipleSavesAndReplay() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for n in 1...7 {
            let data = try JSONSerialization.data(withJSONObject: ["live": true, "received": n])
            try PlaybackTrial.store(data, live: true, in: folder)
        }
        try PlaybackTrial.store(Data([42]), live: false, in: folder)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).count, 2)
        let file = folder.appendingPathComponent("LastTrial.json")
        let saved = try Data(contentsOf: file)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: saved) as? [String: Any])
        XCTAssertEqual(json["received"] as? Int, 7)
        let older = try XCTUnwrap(json["previousTrials"] as? [[String: Any]])
        XCTAssertEqual(older.compactMap { $0["received"] as? Int }, [6,5,4,3])
        XCTAssertTrue(older.allSatisfy { $0["previousTrials"] == nil })
        XCTAssertThrowsError(try PlaybackTrial.store(Data(), live: true, in: folder))
        XCTAssertEqual(try Data(contentsOf: file), saved)
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("LastReplay.json")), Data([42]))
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
