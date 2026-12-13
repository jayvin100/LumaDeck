import Foundation
import XCTest
@testable import LumaDeck

final class PlaybackRecorderTests: XCTestCase {
    private final class Clock {
        var now = 10.0
    }

    private func emit(_ t: Telemetry, _ n: UInt64, at time: Double, generation: UInt64 = 0) {
        for event: FrameEvent in [.received, .decoded, .submitted, .completed(gpuMS: 6, gpuEnd: time + 0.006),
                                  .presented(at: time + 0.014)] {
            t.record(event, sequence: n, arrival: time, generation: generation)
        }
    }

    private func reports(_ root: URL) throws -> [[String: Any]] {
        let dir = root.appendingPathComponent("PlaybackSessions")
        let runs = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        XCTAssertEqual(runs.count, 1)
        let parts = try FileManager.default.contentsOfDirectory(at: try XCTUnwrap(runs.first),
                                                               includingPropertiesForKeys: nil)
        return try parts.sorted { $0.lastPathComponent < $1.lastPathComponent }.map {
            let data = try Data(contentsOf: $0)
            let text = String(decoding: data, as: UTF8.self)
            for key in ["previousTrials", "sequence", "generation", "host", "credential", "registration", "address"] {
                XCTAssertFalse(text.contains(key))
            }
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
    }

    private func counts(_ report: [String: Any]) throws -> [String: Int] {
        let video = try XCTUnwrap(report["video"] as? [String: Any])
        return try XCTUnwrap(video["counts"] as? [String: Int])
    }

    @MainActor
    func testSixHoursPreserveAllSectionsAndFinalPartialWithIndependentManualTrial() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let t = Telemetry(), c = Clock()
        let writer = PlaybackArchive(root: folder)
        let recorder = PlaybackRecorder(telemetry: t, archive: writer, clock: { c.now })
        recorder.start(attempt: nil)
        recorder.start(attempt: nil)
        let dense = ProcessInfo.processInfo.environment["LUMADECK_LONG_RECORDING_TEST"] == "1"
        let frames = dense ? 3600 : 2
        for minute in 0..<360 {
            if minute == 2 { t.beginTrial { c.now } }
            let start = c.now
            for i in 0..<frames {
                emit(t, UInt64(minute * frames + i), at: start + Double(i) * 60 / Double(frames))
                if dense && (i + 1).isMultiple(of: 60) {
                    c.now += 1
                    recorder.tick(attempt: nil, visible: true)
                }
            }
            if !dense {
                c.now += 60
                recorder.tick(attempt: nil, visible: true)
            }
            if minute == 2 { XCTAssertEqual(t.finishTrial()?.counts.presented, frames) }
        }
        emit(t, UInt64(360 * frames), at: c.now + 0.5)
        c.now += 13.25
        recorder.stop(attempt: nil)
        recorder.stop(attempt: nil)
        writer.flush()
        XCTAssertFalse(recorder.active)
        XCTAssertEqual(writer.status.saved, 361)
        XCTAssertEqual(writer.status.failed, 0)
        let saved = try reports(folder)
        XCTAssertEqual(saved.count, 361)
        for (index, report) in saved.dropLast().enumerated() {
            XCTAssertEqual(report["videoSeconds"] as? Double, 60)
            XCTAssertEqual(report["settled"] as? Bool, true)
            XCTAssertEqual(try counts(report)["presented"], frames)
            let video = try XCTUnwrap(report["video"] as? [String: Any])
            let postGPU = try XCTUnwrap(video["postGPUGrid120Hz"] as? [String: Int])
            XCTAssertEqual(postGPU["one"], frames)
            if dense {
                let display = try XCTUnwrap(video["displayGrid120Hz"] as? [String: Int])
                XCTAssertEqual(display["two"], index == 0 ? frames - 1 : frames)
                XCTAssertEqual(display["over26ms"], 0)
            }
        }
        let last = try XCTUnwrap(saved.last)
        XCTAssertEqual(last["videoSeconds"] as? Double, 13.25)
        XCTAssertEqual(try counts(last)["presented"], 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("LastTrial.json").path))
    }

    @MainActor
    func testLateCallbacksAtBoundaryAndReconnect() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let t = Telemetry(), c = Clock()
        let recorder = PlaybackRecorder(telemetry: t, archive: PlaybackArchive(root: folder), clock: { c.now })
        recorder.start(attempt: nil)
        for event: FrameEvent in [.received, .decoded, .submitted] {
            t.record(event, sequence: 1, arrival: 69.99, generation: 0)
        }
        c.now = 70
        recorder.tick(attempt: nil, visible: true)
        t.record(.received, sequence: 2, arrival: 70, generation: 0)
        t.record(.presented(at: 70.004), sequence: 1, arrival: 69.99, generation: 0)
        t.record(.completed(gpuMS: 4), sequence: 1, arrival: 69.99, generation: 0)
        for event: FrameEvent in [.decoded, .submitted, .completed(gpuMS: 6), .presented(at: 70.02)] {
            t.record(event, sequence: 2, arrival: 70, generation: 0)
        }
        c.now = 70.2
        recorder.stop(attempt: nil)
        t.reset(generation: 1, quality: .playback)
        c.now = 80
        recorder.start(attempt: nil)
        emit(t, 3, at: 80.25) // previous generation
        emit(t, 1, at: 80.25, generation: 1)
        c.now = 81
        recorder.stop(attempt: nil)
        recorder.archive.flush()
        let data = try reports(folder)
        XCTAssertEqual(try data.map { try counts($0)["received"] }, [1, 1, 1])
        XCTAssertEqual(try data.map { try counts($0)["adjacentPairs"] }, [0, 1, 0])
        XCTAssertTrue(data.allSatisfy { $0["settled"] as? Bool == true })
    }

    @MainActor
    func testTimestampBeforeRolloverCanArriveAfterItAndQuitDrainsEarlierSources() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let t = Telemetry(), c = Clock()
        let recorder = PlaybackRecorder(telemetry: t, archive: PlaybackArchive(root: folder), clock: { c.now })
        recorder.start(attempt: nil)
        emit(t, 1, at: 69.96)
        c.now = 70
        recorder.tick(attempt: nil, visible: true)
        // No newer source has been admitted. An apparent settled state is insufficient.
        c.now = 70.1
        recorder.tick(attempt: nil, visible: true)
        emit(t, 2, at: 69.99)
        for event: FrameEvent in [.received, .decoded, .submitted] {
            t.record(event, sequence: 3, arrival: 70.2, generation: 0)
        }
        c.now = 70.21
        recorder.freeze(attempt: nil)
        XCTAssertFalse(recorder.finish(force: false))
        emit(t, 4, at: 70.22) // input after cutoff must be ignored
        t.record(.completed(gpuMS: 6), sequence: 3, arrival: 70.2, generation: 0)
        t.record(.presented(at: 70.23), sequence: 3, arrival: 70.2, generation: 0)
        XCTAssertTrue(recorder.finish(force: false))
        recorder.archive.flush()
        let parts = try reports(folder)
        XCTAssertEqual(try parts.map { try counts($0)["presented"] }, [2, 1])
        XCTAssertEqual(try parts.map { try counts($0)["received"] }, [2, 1])
        XCTAssertTrue(parts.allSatisfy { $0["settled"] as? Bool == true })
        XCTAssertEqual(try XCTUnwrap(parts.last?["videoSeconds"] as? Double), 0.21, accuracy: 0.0001)
    }

    @MainActor
    func testUnsettledTailIsRetainedAndWriteFailureReported() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        for destination in [folder, nil] {
            let t = Telemetry(), c = Clock()
            let recorder = PlaybackRecorder(telemetry: t, archive: PlaybackArchive(root: destination), clock: { c.now })
            recorder.start(attempt: nil)
            t.record(.received, sequence: 1, arrival: 10.2, generation: 0)
            c.now = 11
            recorder.stop(attempt: nil)
            recorder.archive.flush()
            if destination == nil {
                XCTAssertEqual(recorder.archive.status.failed, 1)
                XCTAssertTrue(recorder.menuTitle.contains("failed"))
            } else {
                XCTAssertEqual(try reports(folder).first?["settled"] as? Bool, false)
            }
        }
    }
}
