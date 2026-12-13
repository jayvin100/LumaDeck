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
        XCTAssertEqual(ld_audio_pull(ring, &output, 256), 0)
        XCTAssertEqual(ld_audio_push(ring, input, 480), 480)
        XCTAssertEqual(ld_audio_pull(ring, &output, 256), 256)
        XCTAssertEqual(ld_audio_padding(ring), 3 * 256 + 64)
        XCTAssertEqual(ld_audio_underruns(ring), 1)
    }

    func testBurstyPairsRecoverWithoutRepeatedTrimmingOrSilence() throws {
        // Two packets every 20 ms, with a repeating 0–7 ms batch delay.
        // An isolated late batch should not start a trim / underrun cycle.
        for slice in [128, 256, 512] {
            let ring = try XCTUnwrap(ld_audio_create(48000, 2))
            defer { ld_audio_destroy(ring) }
            let packet = [Int16](repeating: 7, count: 960)
            var output = [Int16](repeating: -1, count: 2 * slice)
            var pair = 0, next = 0
            for time in stride(from: 0, to: 60 * 48000, by: slice) {
                if next <= time {
                    for _ in 0..<2 { XCTAssertEqual(ld_audio_push(ring, packet, 480), 480) }
                    pair += 1
                    next = pair * 960 + (pair * 97) % 337
                }
                let count = ld_audio_pull(ring, &output, UInt32(slice))
                if time >= 48000 { XCTAssertEqual(count, UInt32(slice)) }
            }
            XCTAssertLessThanOrEqual(ld_audio_underruns(ring), 1)
            XCTAssertLessThanOrEqual(ld_audio_queued(ring), 2400)
            XCTAssertEqual(ld_audio_dropped(ring), 0)
            XCTAssertEqual(ld_audio_padding(ring) + ld_audio_rendered(ring), UInt64(60 * 48000))
        }
    }

    func testLatePullOfRetiringAudioUnitIsCountedOnce() throws {
        let first = try XCTUnwrap(ld_audio_create(48000, 1))
        let second = try XCTUnwrap(ld_audio_create(48000, 1))
        defer { ld_audio_destroy(first); ld_audio_destroy(second) }
        let ledger = AudioAccounting()
        let input = [Int16](repeating: 9, count: 960)
        var output = [Int16](repeating: 0, count: 480)
        ledger.attach(first)
        XCTAssertEqual(ld_audio_push(first, input, 960), 960)
        XCTAssertEqual(ld_audio_pull(first, &output, 480), 480)
        ledger.attach(second)
        XCTAssertEqual(ledger.totals.rendered, 480)
        XCTAssertEqual(ld_audio_pull(first, &output, 480), 480)
        XCTAssertEqual(ld_audio_pull(first, &output, 480), 0)
        XCTAssertEqual(ledger.totals.rendered, 960)
        ledger.retire(first)
        XCTAssertEqual(ledger.totals.rendered, 960)
        XCTAssertEqual(ledger.totals.padding, 480)
        XCTAssertEqual(ledger.totals.gaps, 1)
        XCTAssertEqual(ld_audio_push(second, input, 960), 960)
        XCTAssertEqual(ld_audio_pull(second, &output, 480), 480)
        ledger.retire(second)
        XCTAssertEqual(ledger.totals.accepted, 1920)
        XCTAssertEqual(ledger.totals.pulls, 4)
        XCTAssertEqual(ledger.totals.depthSum, 480 + 0 + 0 + 480)
        XCTAssertEqual(ledger.totals.rendered, 1440)
        XCTAssertEqual(ledger.totals.dropped, 480)
        XCTAssertEqual(ledger.totals.rejected, 0)
    }

    func testPostPullDepthIncludesPrefillAndExcludesTrimsAndRejectedPushes() throws {
        let ring = try XCTUnwrap(ld_audio_create(48000, 1))
        defer { ld_audio_destroy(ring) }
        let input = [Int16](repeating: 9, count: 16384)
        var output = [Int16](repeating: 0, count: 512)
        XCTAssertEqual(ld_audio_push(ring, input, 480), 480)
        XCTAssertEqual(ld_audio_pull(ring, &output, 512), 0)
        XCTAssertEqual(ld_audio_depth_sum(ring), 480)
        XCTAssertEqual(ld_audio_push(ring, input, 2400), 2400)
        XCTAssertEqual(ld_audio_pull(ring, &output, 512), 512)
        XCTAssertEqual(ld_audio_trimmed(ring), 2880 - 992)
        XCTAssertEqual(ld_audio_depth_sum(ring), 960)
        XCTAssertEqual(ld_audio_push(ring, input, 16384), 0)
        XCTAssertEqual(ld_audio_pull(ring, &output, 512), 0)
        XCTAssertEqual(ld_audio_pulls(ring), 3)
        XCTAssertEqual(ld_audio_depth_sum(ring), 960)
        XCTAssertEqual(ld_audio_accepted(ring), 2880)
        XCTAssertEqual(ld_audio_rejected(ring), 16384)
    }

    func testLongProducerStallsResumeWithoutAnEndlessTrimLoop() throws {
        for milliseconds in [30, 60, 100, 250] {
            for slice in [128, 256, 512] {
                let ring = try XCTUnwrap(ld_audio_create(48000, 2))
                defer { ld_audio_destroy(ring) }
                let packet = [Int16](repeating: 2000, count: 960)
                var output = [Int16](repeating: 0, count: slice * 2)
                let resume = 48000 + milliseconds * 48
                var due = 0
                for tick in stride(from: 0, to: 3 * 48000, by: slice) {
                    if tick < 48000 || tick >= resume {
                        while due <= tick {
                            _ = ld_audio_push(ring, packet, 480)
                            due += 480
                        }
                    }
                    let audible = ld_audio_mix(ring, &output, UInt32(slice))
                    if tick >= resume + 4800 {
                        XCTAssertTrue(audible)
                        XCTAssertEqual(output.first, 2000)
                        XCTAssertEqual(output.last, 2000)
                    }
                }
                XCTAssertGreaterThan(ld_audio_underruns(ring), 0)
                XCTAssertGreaterThan(ld_audio_padding(ring), 0)
                XCTAssertLessThanOrEqual(ld_audio_queued(ring), 2880)
            }
        }
    }

    func testMixerRampsOnlyAtStartStopAndTrim() throws {
        let ring = try XCTUnwrap(ld_audio_create(48000, 2))
        defer { ld_audio_destroy(ring) }
        let pcm = Array(repeating: [Int16(24000), Int16(-24000)], count: 960).flatMap { $0 }
        var out = [Int16](repeating: 10, count: 960)
        XCTAssertEqual(ld_audio_push(ring, pcm, 960), 960)
        XCTAssertTrue(ld_audio_mix(ring, &out, 480))
        XCTAssertEqual(Array(out.prefix(2)), [500, -500])
        XCTAssertEqual(Array(out[94...95]), [24000, -24000])
        XCTAssertTrue(ld_audio_mix(ring, &out, 480))
        XCTAssertEqual(out, Array(pcm.prefix(960)))
        XCTAssertTrue(ld_audio_mix(ring, &out, 480))
        XCTAssertEqual(Array(out.prefix(2)), [23500, -23500])
        XCTAssertTrue(out.dropFirst(94).allSatisfy { $0 == 0 })
        XCTAssertFalse(ld_audio_mix(ring, &out, 480))
        XCTAssertTrue(out.allSatisfy { $0 == 0 })
        XCTAssertEqual(ld_audio_push(ring, pcm, 960), 960)
        XCTAssertTrue(ld_audio_mix(ring, &out, 480))
        XCTAssertEqual(Array(out.prefix(2)), [500, -500])
        let inverted = Array(repeating: [Int16(-24000), Int16(24000)], count: 2880).flatMap { $0 }
        XCTAssertEqual(ld_audio_push(ring, inverted, 2880), 2880)
        XCTAssertTrue(ld_audio_mix(ring, &out, 480))
        XCTAssertGreaterThan(ld_audio_trimmed(ring), 0)
        XCTAssertEqual(Array(out.prefix(2)), [23000, -23000])
        XCTAssertEqual(Array(out[94...95]), [-24000, 24000])
        XCTAssertEqual(ld_audio_rendered(ring), 1920)
    }

    func testMixerCarriesTheWholeFadeAcrossShortPaddingTails() throws {
        let pcm = Array(repeating: [Int16(24000), Int16(-24000)], count: 1536).flatMap { $0 }
        for rate: UInt32 in [8000, 12000, 16000, 24000, 48000] {
            let span = Int(rate / 1000)
            // Includes the 32-frame tail possible with 480-frame packets
            // and 512-frame pulls, and a one-frame tail at a route change.
            for tail in 1...span {
                let ring = try XCTUnwrap(ld_audio_create(rate, 2))
                defer { ld_audio_destroy(ring) }
                let frames = UInt32(1536 - tail)
                var out = [Int16](repeating: 0, count: 1024)
                XCTAssertEqual(ld_audio_push(ring, pcm, frames), frames)
                for _ in 0..<3 { XCTAssertTrue(ld_audio_mix(ring, &out, 512)) }
                var fade = Array(out.suffix(tail * 2))
                for _ in tail..<span {
                    // The output unit must play the continuation even when
                    // there is no source PCM in this callback.
                    XCTAssertTrue(ld_audio_mix(ring, &out, 1))
                    fade += out.prefix(2)
                }
                for i in 0..<span {
                    let sample = Int16(24000 - 24000 * (i + 1) / span)
                    XCTAssertEqual(fade[i * 2], sample)
                    XCTAssertEqual(fade[i * 2 + 1], -sample)
                }
                XCTAssertEqual(ld_audio_padding(ring), UInt64(span))
                XCTAssertEqual(ld_audio_rendered(ring), UInt64(frames))
                XCTAssertEqual(ld_audio_underruns(ring), 1)
                XCTAssertFalse(ld_audio_mix(ring, &out, 1))
            }
        }
    }

    func testShortStartupRampAndResetWithoutOpeningDevice() throws {
        let ring = try XCTUnwrap(ld_audio_create(48000, 1))
        defer { ld_audio_destroy(ring) }
        let pcm = Array(repeating: Int16(24000), count: 512)
        var out = [Int16](repeating: 0, count: 512)
        XCTAssertEqual(ld_audio_push(ring, pcm, 512), 512)
        for i in 0..<4 {
            XCTAssertTrue(ld_audio_mix(ring, &out, 16))
            for j in 0..<16 {
                XCTAssertEqual(out[j], Int16(min(48, i * 16 + j + 1) * 500))
            }
        }
        XCTAssertTrue(ld_audio_mix(ring, &out, 449))
        XCTAssertEqual(out[448], 23500)
        ld_audio_stop(ring)
        XCTAssertFalse(ld_audio_mix(ring, &out, 16))
        XCTAssertTrue(out.prefix(16).allSatisfy { $0 == 0 })
        XCTAssertEqual(ld_audio_push(ring, pcm, 512), 512)
        XCTAssertTrue(ld_audio_mix(ring, &out, 16))
        XCTAssertEqual(out[0], 500)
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

    func testLargePullTrimsBeforeNextPacketBurst() throws {
        // A large output slice can make the usual five-slice threshold
        // unreachable. Preserve enough audio for a grouped packet arrival.
        for slice: UInt32 in [2048, 4096] {
            let ring = try XCTUnwrap(ld_audio_create(48000, 1))
            defer { ld_audio_destroy(ring) }
            let input = (0..<7680).map { Int16($0) }
            var output = [Int16](repeating: -1, count: Int(slice))
            XCTAssertEqual(ld_audio_push(ring, input, 7680), 7680)
            XCTAssertEqual(ld_audio_pull(ring, &output, slice), slice)
            let start = 7680 - 1440 - Int(slice)
            XCTAssertTrue(output.elementsEqual(input[start..<6240]))
            XCTAssertEqual(ld_audio_trimmed(ring), UInt64(start))
            XCTAssertEqual(ld_audio_queued(ring), 1440)
            // One callback's worth of packets plus a short burst.
            let burst: UInt32 = slice == 2048 ? 2880 : 5280
            XCTAssertEqual(ld_audio_push(ring, input, burst), burst)
            XCTAssertEqual(ld_audio_pull(ring, &output, slice), slice)
            XCTAssertEqual(ld_audio_rejected(ring), 0)
            XCTAssertEqual(ld_audio_padding(ring), 0)
        }
    }

    func testLargePullAfterTrimCoversGroupedPacketsAtEveryPhase() throws {
        let input = [Int16](repeating: 1, count: 7680)
        var output = [Int16](repeating: 0, count: 4096)
        for slice in [2048, 4096] {
            for group in 1...3 {
                for phase in stride(from: 1, through: 480 * group, by: 32) {
                    let ring = try XCTUnwrap(ld_audio_create(48000, 1))
                    defer { ld_audio_destroy(ring) }
                    XCTAssertEqual(ld_audio_push(ring, input, 7680), 7680)
                    var next = phase
                    for time in stride(from: 0, to: 48000 * 12, by: slice) {
                        while next <= time {
                            for _ in 0..<group { ld_audio_push(ring, input, 480) }
                            next += 480 * group
                        }
                        ld_audio_pull(ring, &output, UInt32(slice))
                    }
                    XCTAssertEqual(ld_audio_rejected(ring), 0)
                    XCTAssertEqual(ld_audio_padding(ring), 0)
                }
            }
        }
    }

    func testVeryLargePullCanPrimeWithoutRepeatedOverflow() throws {
        let ring = try XCTUnwrap(ld_audio_create(48000, 1))
        defer { ld_audio_destroy(ring) }
        let packet = [Int16](repeating: 3, count: 480)
        var output = [Int16](repeating: 0, count: 7200)
        for i in 0..<10 {
            for _ in 0..<15 { XCTAssertEqual(ld_audio_push(ring, packet, 480), 480) }
            XCTAssertEqual(ld_audio_pull(ring, &output, 7200), i == 0 ? 0 : 7200)
        }
        XCTAssertEqual(ld_audio_rejected(ring), 0)
        XCTAssertEqual(ld_audio_underruns(ring), 0)
    }

    func testRouteRestartDiscardsOnlyOldSamplesAndPendingOverflow() throws {
        for channels: UInt32 in [1, 2] {
            for count: UInt32 in [1440, 16384] {
                let ring = try XCTUnwrap(ld_audio_create(48000, channels))
                defer { ld_audio_destroy(ring) }
                let old = [Int16](repeating: 1, count: Int(count * channels))
                let fresh = [Int16](repeating: 2, count: Int(1440 * channels))
                var output = [Int16](repeating: 0, count: Int(512 * channels))
                XCTAssertEqual(ld_audio_push(ring, old, count), count)
                if count == 16384 { XCTAssertEqual(ld_audio_push(ring, old, 480), 0) }
                ld_audio_stop(ring)
                ld_audio_discard_stopped(ring)
                XCTAssertEqual(ld_audio_trimmed(ring), UInt64(count))
                XCTAssertEqual(ld_audio_push(ring, fresh, 1440), 1440)
                XCTAssertEqual(ld_audio_pull(ring, &output, 512), 512)
                XCTAssertTrue(output.allSatisfy { $0 == 2 })
            }
        }
    }

    func testLargePullNeverTrimsBelowPrefill() throws {
        let ring = try XCTUnwrap(ld_audio_create(48000, 1))
        defer { ld_audio_destroy(ring) }
        let input = [Int16](repeating: 7, count: 7680)
        var output = [Int16](repeating: -1, count: 7200)
        XCTAssertEqual(ld_audio_push(ring, input, 7440), 7440)
        XCTAssertEqual(ld_audio_pull(ring, &output, 7200), 0)
        XCTAssertEqual(ld_audio_trimmed(ring), 0)
        XCTAssertEqual(ld_audio_push(ring, input, 240), 240)
        XCTAssertEqual(ld_audio_pull(ring, &output, 7200), 7200)
        XCTAssertEqual(ld_audio_queued(ring), 480)
    }

    func testOverrunFlushAndCatchUp() throws {
        let ring = try XCTUnwrap(ld_audio_create(48000, 1))
        defer { ld_audio_destroy(ring) }
        let input = (0..<16384).map { Int16($0) }
        var output = Array(repeating: Int16(1), count: 480)
        XCTAssertEqual(ld_audio_queued(ring), 0)
        XCTAssertEqual(ld_audio_push(ring, input, 16384), 16384)
        XCTAssertEqual(ld_audio_queued(ring), 16384)
        XCTAssertEqual(ld_audio_push(ring, input, 1), 0)
        XCTAssertEqual(ld_audio_pull(ring, &output, 480), 0)
        XCTAssertTrue(output.allSatisfy { $0 == 0 })
        XCTAssertEqual(ld_audio_dropped(ring), 16385)
        XCTAssertEqual(ld_audio_rejected(ring), 1)
        XCTAssertEqual(ld_audio_queued(ring), 0)
        XCTAssertEqual(ld_audio_push(ring, input, 2400), 2400)
        XCTAssertEqual(ld_audio_pull(ring, &output, 480), 480)
        XCTAssertEqual(output, Array(input[1440..<1920]))
        XCTAssertEqual(ld_audio_dropped(ring), 16385 + 1440)
        XCTAssertEqual(ld_audio_rendered(ring), 480)
        XCTAssertEqual(ld_audio_queued(ring), 480)
    }

    func testVirtualClockDrift() throws {
        // A ten-minute run at 100 ppm moves the clocks apart by 2,880 frames.
        // Keep the uncorrected control so we know the trial reaches both limits.
        let slow = try simulate(ppm: -100, slice: 256, correct: false)
        let fast = try simulate(ppm: 100, slice: 256, correct: false)
        XCTAssertGreaterThan(slow.gaps, 1)
        XCTAssertGreaterThan(fast.dropped, 0)

        // Jitter envelopes in input frames correspond to 0, ±0.5 and ±4 ms.
        for (slice, jitter) in [(256, 0), (128, 24), (256, 24), (512, 24), (256, 192)] {
            for ppm in [-100, 0, 100] {
                let result = try simulate(ppm: ppm, slice: slice, correct: true, jitter: jitter)
                let label = "\(slice) frames at \(ppm) ppm, jitter \(jitter)"
                XCTAssertEqual(result.gaps, 0, label)
                XCTAssertEqual(result.dropped, 0, label)
                XCTAssertGreaterThan(result.minimum, 0, label)
                XCTAssertLessThan(result.maximum, 1280, label)
                XCTAssertLessThanOrEqual(result.adjustments, 600 * 20, label)
                XCTAssertEqual(result.start, slice == 512 ? 1024 : 512, label)
                if ppm == 0 {
                    XCTAssertEqual(result.adjustments, 0, label)
                } else {
                    XCTAssertGreaterThan(result.net * ppm, 0, label)
                }
            }
        }
    }

    func testStereoCorrectionPreservesChannelsAndEndpoints() {
        let samples: [Int16] = [0, 0, 100, -100, 200, -200, 300, -300]
        var shorter = [Int16](repeating: 0, count: 6)
        var longer = [Int16](repeating: 0, count: 10)
        interpolate(samples, frames: 4, into: &shorter)
        interpolate(samples, frames: 4, into: &longer)
        XCTAssertEqual(shorter, [0, 0, 150, -150, 300, -300])
        XCTAssertEqual(longer, [0, 0, 75, -75, 150, -150, 225, -225, 300, -300])
    }

    private struct Trial {
        var start: Int?
        var minimum = Int.max, maximum = 0
        var adjustments = 0, net = 0
        var gaps: UInt64 = 0, dropped: UInt64 = 0
    }

    // Offline experiment only. Use the real 48 kHz ring and advance time in
    // output frames. Displace each 10 ms packet from its nominal time using
    // a deterministic sequence over the entire jitter range.
    private func simulate(ppm: Int, slice: Int, correct: Bool, jitter: Int = 0) throws -> Trial {
        let ring = try XCTUnwrap(ld_audio_create(48000, 2))
        defer { ld_audio_destroy(ring) }
        let packet = (0..<480).flatMap { [Int16($0), Int16(-$0)] }
        var output = [Int16](repeating: 0, count: slice * 2)
        var scratch = [Int16](repeating: 0, count: (slice + 1) * 2)
        var packets = 0, due = 0
        var sum = 0, slices = 0, direction = 0, sinceChange = 0
        var result = Trial()
        for tick in stride(from: 0, to: 600 * 48000, by: slice) {
            while due * 1_000_000 <= tick * (1_000_000 + ppm) {
                guard ld_audio_push(ring, packet, 480) == 480 else {
                    XCTFail("Unexpected ring overrun")
                    return result
                }
                packets += 1
                due = packets * 480 + (packets * 23) % (2 * jitter + 1) - jitter
            }

            // At most one frame per 50 ms (417 ppm). Leave PCM untouched
            // between corrections. Reset the estimate after any starvation.
            let delta = correct && sinceChange >= 2400 ? direction : 0
            let wanted = UInt32(slice + delta)
            let read = delta == 0 ? ld_audio_pull(ring, &output, wanted)
                                  : ld_audio_pull(ring, &scratch, wanted)
            guard read == wanted else {
                sum = 0
                slices = 0
                direction = 0
                sinceChange = 0
                continue
            }
            if delta != 0 {
                interpolate(scratch, frames: Int(read), into: &output)
                result.adjustments += 1
                result.net += delta
                sinceChange = 0
            }
            sinceChange += slice
            let queued = Int(ld_audio_queued(ring))
            if result.start == nil { result.start = tick }
            result.minimum = min(result.minimum, queued)
            result.maximum = max(result.maximum, queued)

            // Average one second of post-pull depths. Allow 9.5–16.7 ms of
            // queued audio. A 400-frame lower bound starved at ±4 ms jitter.
            sum += queued
            slices += 1
            if slices * slice >= 48000 {
                direction = sum < 456 * slices ? -1 : (sum > 800 * slices ? 1 : 0)
                sum = 0
                slices = 0
            }
        }
        result.gaps = ld_audio_underruns(ring)
        result.dropped = ld_audio_dropped(ring)
        return result
    }

    // Spread the one-frame adjustment across a slice at the same phase for
    // both channels. Audibility and high-frequency attenuation need evaluation.
    private func interpolate(_ input: [Int16], frames: Int, into output: inout [Int16]) {
        let span = output.count / 2 - 1
        for i in 0...span {
            let position = i * (frames - 1)
            let a = position / span
            let b = min(a + 1, frames - 1)
            let fraction = position % span
            for c in 0..<2 {
                let x = Int(input[2 * a + c]), y = Int(input[2 * b + c])
                output[2 * i + c] = Int16((x * (span - fraction) + y * fraction) / span)
            }
        }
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
        XCTAssertEqual(sound.queuedFrames, 0)
        XCTAssertEqual(sound.underruns, 0)
        XCTAssertEqual(sound.droppedFrames, 0)
    }
}
