import Foundation
import XCTest
@testable import LumaDeck

final class PlaybackRecorderTests: XCTestCase {
    private final class Clock {
        var now = 10.0
    }

    private func emit(_ t: Telemetry, _ n: UInt64, at time: Double, generation: UInt64 = 0) {
        for event: FrameEvent in [.received, .decoded, .submitted, .completed(gpuMS: 6),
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
        for minute in 0..<360 {
            if minute == 2 { t.beginTrial { c.now } }
            emit(t, UInt64(minute * 2), at: c.now + 0.1)
            emit(t, UInt64(minute * 2 + 1), at: c.now + 59.95)
            c.now += 60
            recorder.tick(attempt: nil, visible: true)
            if minute == 2 { XCTAssertEqual(t.finishTrial()?.counts.presented, 2) }
        }
        emit(t, 720, at: c.now + 0.5)
        c.now += 13.25
        recorder.stop(attempt: nil)
        recorder.stop(attempt: nil)
        writer.flush()
        XCTAssertFalse(recorder.active)
        XCTAssertEqual(writer.status.saved, 361)
        XCTAssertEqual(writer.status.failed, 0)
        let saved = try reports(folder)
        XCTAssertEqual(saved.count, 361)
        for report in saved.dropLast() {
            XCTAssertEqual(report["videoSeconds"] as? Double, 60)
            XCTAssertEqual(report["settled"] as? Bool, true)
            XCTAssertEqual(try counts(report)["presented"], 2)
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
