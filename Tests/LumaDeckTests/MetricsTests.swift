import XCTest
@testable import LumaDeck

final class MetricsTests: XCTestCase {
    private func report(_ telemetry: Telemetry) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(telemetry.report().utf8)) as? [String: Any])
    }

    private func fill(_ controller: inout QualityController, windows: Int, ms: Double) {
        for _ in 0..<(120 * windows) { controller.completed(ms) }
    }

    func testTimingBoundsAndVariance() {
        var timing = Timing()
        for value in [Double.nan, .infinity, 0, -10] { timing.add(value) }
        XCTAssertEqual(timing.count, 0)
        XCTAssertNil(timing.summary.p95)
        for n in 1...100 { timing.add(Double(n)) }
        let s = timing.summary
        XCTAssertEqual(s.count, 100)
        XCTAssertEqual(s.mean, 50.5)
        XCTAssertEqual(s.variance, 833.25)
        XCTAssertEqual(s.p50, 50)
        XCTAssertEqual(s.p90, 90)
        XCTAssertEqual(s.p95, 95)
        XCTAssertEqual(s.p99, 99)
        for _ in 0..<10 { timing.add(500) }
        XCTAssertNil(timing.summary.p95)
        XCTAssertEqual(timing.summary.overflow, 10)
    }

    func testPresentationSeparatesHostTimesAndFailureEvents() throws {
        let t = Telemetry()
        t.reset(generation: 4, quality: .playback)
        for event: FrameEvent in [.received, .decoded, .submitted, .completed(gpuMS: 9),
                                  .presented(at: 100.015625), .presented(at: 0), .presented(at: .nan),
                                  .skipped, .failed, .replaced, .rejected, .reused] {
            t.record(event, sequence: 1, arrival: 100, generation: 4)
        }
        t.record(.received, sequence: 1, arrival: 100, generation: 3)
        t.record(.completed(gpuMS: 0), sequence: 2, arrival: 101, generation: 4)
        let r = try report(t)
        let c = try XCTUnwrap(r["counts"] as? [String: Int])
        for key in ["received", "decoded", "submitted", "presented", "failed", "replaced",
                    "rejected", "reused", "gpuTimeUnavailable"] {
            XCTAssertEqual(c[key], 1, key)
        }
        XCTAssertEqual(c["skipped"], 3)
        XCTAssertEqual(c["completed"], 2)
        XCTAssertEqual((r["gpuMS"] as? [String: Any])?["p95"] as? Double, 9)
        XCTAssertEqual((r["arrivalToPresentationMS"] as? [String: Any])?["p50"] as? Double, 15.625)
        XCTAssertEqual((r["gpuMSByQuality"] as? [String: [String: Any]])?["Playback"]?["count"] as? Int, 1)
        XCTAssertEqual(try report(t)["quality"] as? String, "Playback")
        t.reset(generation: 5, quality: .playback)
        t.record(.received, sequence: 2, arrival: 100, generation: 4)
        XCTAssertEqual((try report(t)["counts"] as? [String: Int])?["received"], 0)
        XCTAssertEqual(try report(t)["quality"] as? String, "Playback")
    }

    func testConcurrentFixedModeAccounting() throws {
        let t = Telemetry()
        t.reset(generation: 2, quality: .playback)
        DispatchQueue.concurrentPerform(iterations: 512) { i in
            t.record(.received, sequence: UInt64(i), arrival: 1, generation: 2)
            t.record(.completed(gpuMS: 20), sequence: UInt64(i), arrival: 1, generation: 2)
            if i % 64 == 0 { _ = t.snapshot() }
        }
        XCTAssertEqual(try report(t)["quality"] as? String, "Playback")
        let c = try XCTUnwrap(try report(t)["counts"] as? [String: Int])
        XCTAssertEqual(c["received"], 512)
        XCTAssertEqual(c["completed"], 512)
    }

    func testAdaptivePressureAndFailedProbeBackoff() {
        var a = QualityController(.adaptive, now: 0)
        XCTAssertEqual(a.current, .spatial)
        fill(&a, windows: 15, ms: 4)
        a.update(now: 29, thermal: .nominal, memory: .normal)
        XCTAssertEqual(a.current, .spatial)
        a.update(now: 30, thermal: .nominal, memory: .normal)
        XCTAssertEqual(a.current, .advanced)
        fill(&a, windows: 1, ms: 15)
        a.update(now: 32, thermal: .nominal, memory: .normal)
        XCTAssertEqual(a.current, .advanced)
        fill(&a, windows: 1, ms: 15)
        a.update(now: 34, thermal: .nominal, memory: .normal)
        XCTAssertEqual(a.current, .spatial)
        fill(&a, windows: 15, ms: 4)
        a.update(now: 64, thermal: .nominal, memory: .normal)
        XCTAssertEqual(a.current, .spatial)
        a.update(now: 94, thermal: .nominal, memory: .normal)
        XCTAssertEqual(a.current, .advanced)
        a.update(now: 95, thermal: .serious, memory: .normal)
        XCTAssertEqual(a.current, .spatial)
        a.update(now: 96, thermal: .serious, memory: .normal)
        XCTAssertEqual(a.current, .spatial)
        a.update(now: 97, thermal: .nominal, memory: .critical)
        XCTAssertEqual(a.current, .direct)
    }

    func testAdaptiveDropsAndFairThermalState() {
        var a = QualityController(.adaptive, now: 0)
        for _ in 0..<2 {
            a.drop()
            a.drop()
            fill(&a, windows: 1, ms: 4)
        }
        a.update(now: 4, thermal: .nominal, memory: .normal)
        XCTAssertEqual(a.current, .direct)
        fill(&a, windows: 15, ms: 4)
        a.update(now: 34, thermal: .fair, memory: .normal)
        a.update(now: 35, thermal: .nominal, memory: .normal)
        XCTAssertEqual(a.current, .direct)
    }
}
