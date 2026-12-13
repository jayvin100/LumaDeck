import CAudio
import XCTest
@testable import LumaDeck

final class AudioTests: XCTestCase {
    func testStereoInterleavingAndWrap() throws {
        let ring = try XCTUnwrap(ld_audio_create(48000, 2))
        defer { ld_audio_destroy(ring) }
        // Prime one packet, then consume the preceding one across wraparound.
        let warmup = Array(repeating: Int16(0), count: 960)
        XCTAssertEqual(ld_audio_push(ring, warmup, 480), 480)
        var expected = warmup
        for index in 0..<40 {
            var input = [Int16]()
            for offset in 0..<480 {
                let sample = Int16(index * 480 + offset)
                input.append(sample)
                input.append(-sample)
            }
            XCTAssertEqual(ld_audio_push(ring, input, 480), 480)
            var output = Array(repeating: Int16(0), count: 960)
            XCTAssertEqual(ld_audio_pull(ring, &output, 480), 480)
            XCTAssertEqual(expected, output)
            expected = input
        }
        XCTAssertEqual(ld_audio_underruns(ring), 0)
        XCTAssertEqual(ld_audio_dropped(ring), 0)
    }

    func testPrefillAndUnderrunEpisodes() throws {
        let ring = try XCTUnwrap(ld_audio_create(48000, 1))
        defer { ld_audio_destroy(ring) }
        let input = Array(repeating: Int16(-25), count: 480)
        var output = Array(repeating: Int16(9), count: 256)
        XCTAssertEqual(ld_audio_push(ring, input, 480), 480)
        XCTAssertEqual(ld_audio_pull(ring, &output, 256), 0)
        XCTAssertTrue(output.allSatisfy { $0 == 0 })
        XCTAssertEqual(ld_audio_underruns(ring), 0)
        XCTAssertEqual(ld_audio_push(ring, input, 480), 480)
        for _ in 0..<3 {
            XCTAssertEqual(ld_audio_pull(ring, &output, 256), 256)
            XCTAssertTrue(output.allSatisfy { $0 == -25 })
        }
        XCTAssertEqual(ld_audio_pull(ring, &output, 256), 192)
        XCTAssertTrue(output.prefix(192).allSatisfy { $0 == -25 })
        XCTAssertTrue(output.suffix(64).allSatisfy { $0 == 0 })
        XCTAssertEqual(ld_audio_pull(ring, &output, 256), 0)
        XCTAssertEqual(ld_audio_underruns(ring), 1)
        for _ in 0..<2 { XCTAssertEqual(ld_audio_push(ring, input, 480), 480) }
        XCTAssertEqual(ld_audio_pull(ring, &output, 256), 256)
        XCTAssertEqual(ld_audio_underruns(ring), 1)
    }

    func testPacketArrivalBetweenHardwareSlices() throws {
        let ring = try XCTUnwrap(ld_audio_create(48000, 1))
        defer { ld_audio_destroy(ring) }
        let input = Array(repeating: Int16(123), count: 480)
        var output = Array(repeating: Int16(0), count: 256)
        var nextPacket = 0
        for time in stride(from: 0, to: 48000, by: 256) {
            if nextPacket <= time {
                XCTAssertEqual(ld_audio_push(ring, input, 480), 480)
                nextPacket += 480
            }
            let read = ld_audio_pull(ring, &output, 256)
            XCTAssertEqual(read, time < 480 ? 0 : 256)
        }
        XCTAssertEqual(ld_audio_underruns(ring), 0)
        XCTAssertEqual(ld_audio_dropped(ring), 0)
    }

    func testOverrunFlushAndCatchUp() throws {
        let ring = try XCTUnwrap(ld_audio_create(48000, 1))
        defer { ld_audio_destroy(ring) }
        let input = (0..<8192).map { Int16($0) }
        var output = Array(repeating: Int16(1), count: 480)
        XCTAssertEqual(ld_audio_push(ring, input, 8192), 8192)
        XCTAssertEqual(ld_audio_push(ring, input, 1), 0)
        XCTAssertEqual(ld_audio_pull(ring, &output, 480), 0)
        XCTAssertTrue(output.allSatisfy { $0 == 0 })
        XCTAssertEqual(ld_audio_dropped(ring), 8193)
        XCTAssertEqual(ld_audio_push(ring, input, 2400), 2400)
        XCTAssertEqual(ld_audio_pull(ring, &output, 480), 480)
        XCTAssertEqual(output, Array(input[1440..<1920]))
        XCTAssertEqual(ld_audio_dropped(ring), 8193 + 1440)
        XCTAssertEqual(ld_audio_rendered(ring), 480)
    }

    func testInvalidFormatsAndRepeatedStopWithoutOpeningDevice() {
        XCTAssertNil(ld_audio_create(0, 2))
        XCTAssertNil(ld_audio_create(48000, 0))
        XCTAssertNil(ld_audio_create(48000, 3))
        let sound = SoundOutput()
        XCTAssertEqual(sound.status, "waiting")
        sound.configure(rate: 0, channels: 2)
        XCTAssertEqual(sound.status, "unsupported format")
        sound.push([100, 200], frames: 1)
        sound.stop()
        sound.stop()
        XCTAssertEqual(sound.status, "stopped")
        XCTAssertEqual(sound.underruns, 0)
        XCTAssertEqual(sound.droppedFrames, 0)
    }
}
