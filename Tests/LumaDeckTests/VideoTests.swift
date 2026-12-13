import CoreMedia
import CoreVideo
import XCTest
@testable import LumaDeck

final class VideoTests: XCTestCase {
    private let vps: [UInt8] = [0x40, 1, 0x80]
    private let sps: [UInt8] = [0x42, 1, 0x80]
    private let pps: [UInt8] = [0x44, 1, 0x80]
    private let sei: [UInt8] = [0x4e, 1, 0x80]
    private let idr: [UInt8] = [0x26, 1, 0x80, 0, 0, 3, 1, 0x88]
    private let p: [UInt8] = [0x02, 1, 0x80]

    private func annexB(_ nals: [[UInt8]]) -> [UInt8] {
        var bytes: [UInt8] = []
        for (index, nal) in nals.enumerated() {
            bytes += (index.isMultiple(of: 2) ? [0, 0, 0, 1] : [0, 0, 1])
            bytes += nal
        }
        return bytes
    }

    private func parse(_ bytes: [UInt8]) throws -> HEVCAccessUnit? {
        try bytes.withUnsafeBytes { try HEVCAccessUnit($0) }
    }

    func testSeparateProfileAndDependentPicture() throws {
        let header = try XCTUnwrap(parse(annexB([vps, sps, pps, sei])))
        XCTAssertEqual(header.parameters, [32: Data(vps), 33: Data(sps), 34: Data(pps)])
        XCTAssertEqual(header.headerSEI, [Data(sei)])
        XCTAssertNil(header.picture)
        let dependent = try XCTUnwrap(parse(annexB([p])))
        XCTAssertFalse(dependent.randomAccess)
        XCTAssertEqual(try dependent.picture?.dataBytes(), Data([0, 0, 0, 3] + p))
    }

    func testRepeatedInlineSetsPreserveProfileUntilReplacement() throws {
        let light: [UInt8] = [0x4e, 1, 144, 4, 3, 232, 1, 144, 128]
        let display: [UInt8] = [0x4e, 1, 137, 24] + Array(UInt8(1)...24) + [128]
        func unit(_ nals: [[UInt8]]) throws -> HEVCAccessUnit {
            try XCTUnwrap(parse(annexB(nals)))
        }
        var profile = HEVCProfile()
        XCTAssertNil(profile.stage(try unit([vps, sps, pps, display, light])))
        let initial = try XCTUnwrap(profile.stage(try unit([idr])))
        XCTAssertEqual(initial, [vps, sps, pps, display, light].map { Data($0) })
        let original = profile.hdr
        XCTAssertEqual(original.light, Data([3, 232, 1, 144]))
        XCTAssertEqual(original.display, Data(UInt8(1)...24))
        XCTAssertEqual(profile.stage(try unit([vps, sps, pps, idr])), initial)
        XCTAssertEqual(profile.hdr, original)
        let changedLight: [UInt8] = [0x4e, 1, 144, 4, 4, 5, 6, 7, 128]
        let inline = try unit([vps, sps, pps, changedLight, idr])
        XCTAssertEqual(profile.stage(inline), initial)
        XCTAssertEqual(inline.hdr.light, Data([4, 5, 6, 7]))
        XCTAssertEqual(profile.hdr, original)

        var changed = profile
        let replacement = try XCTUnwrap(changed.stage(try unit([vps, sps + [1], pps, idr])))
        XCTAssertEqual(replacement.count, 3)
        XCTAssertEqual(changed.hdr, StaticHDR())
        // A fresh standalone profile with no SEI deliberately clears HDR.
        XCTAssertNil(profile.stage(try unit([vps, sps, pps])))
        XCTAssertNil(profile.stage(try unit([p])))
        XCTAssertEqual(profile.stage(try unit([idr])), [vps, sps, pps].map { Data($0) })
        XCTAssertEqual(profile.hdr, StaticHDR())
    }

    func testMixedPrefixesAUDAndMultipleSlicesSurviveCallback() throws {
        let aud: [UInt8] = [0x46, 1, 0x10]
        let second: [UInt8] = [0x26, 1, 0x40]
        var bytes = annexB([aud, vps, sps, pps, sei, idr, second]) + [0, 0]
        let unit = try XCTUnwrap(parse(bytes))
        bytes.removeAll()
        XCTAssertTrue(unit.randomAccess)
        XCTAssertEqual(unit.parameters.count, 3)
        XCTAssertTrue(unit.headerSEI.isEmpty)
        var expected = Data()
        for nal in [aud, sei, idr, second] {
            expected.append(contentsOf: [0, 0, 0, UInt8(nal.count)])
            expected.append(contentsOf: nal)
        }
        XCTAssertEqual(try unit.picture?.dataBytes(), expected)
    }

    func testRejectsBadHeadersMissingFirstSliceAndJoinedPictures() throws {
        let malformed: [[UInt8]] = [
            [], [1, 2, 3], [0, 0, 1], annexB([[]]), annexB([[0x26, 1]]),
            annexB([[0x26, 0, 0x80]]), annexB([[0xa6, 1, 0x80]]),
            annexB([[0x26, 1, 0x40]]), annexB([p, p]), annexB([idr, sps]),
            annexB([idr, []]), annexB([[], idr]), [0xff] + annexB([idr])
        ]
        for bytes in malformed {
            XCTAssertNil(try parse(bytes), "Accepted invalid NAL sequence \(bytes)")
        }
    }

    func testHeaderDoesNotCountAsPictureAndFinishIsTerminal() {
        let capture = VideoCapture()
        let decoder = VideoDecoder(generation: 17, measure: { event, sequence, arrival, generation in
            XCTAssertEqual(arrival, 1.25)
            XCTAssertEqual(generation, 17)
            switch event {
            case .received: capture.record("received \(sequence)")
            case .rejected: capture.record("rejected \(sequence)")
            default: XCTFail("Unexpected decoder event")
            }
        }, output: { _ in XCTFail("Unexpected frame") }, failure: { XCTFail($0) })
        func push(_ nals: [[UInt8]]) -> Bool {
            annexB(nals).withUnsafeBytes { decoder.push($0, arrival: 1.25) }
        }
        XCTAssertTrue(push([vps]))
        XCTAssertTrue(push([sps, pps]))
        XCTAssertFalse(push([p]))
        XCTAssertFalse(push([[]]))
        decoder.finish()
        decoder.finish()
        XCTAssertFalse(push([vps]))
        XCTAssertEqual(capture.events, ["received 1", "rejected 1", "received 2", "rejected 2"])
    }

    func testLateCallbacksCannotRegressPresentationOrder() throws {
        var image: CVPixelBuffer?
        let status = CVPixelBufferCreate(nil, 16, 16, kCVPixelFormatType_32BGRA, nil, &image)
        XCTAssertEqual(status, kCVReturnSuccess)
        let buffer = try XCTUnwrap(image)
        let capture = VideoCapture()
        let delivery = VideoDelivery { frame in capture.record(String(frame.sequence)) }
        func offer(_ sequence: UInt64) -> Bool {
            delivery.offer(VideoFrame(buffer: buffer, sequence: sequence, arrival: 0, generation: 1))
        }
        XCTAssertTrue(offer(1))
        XCTAssertTrue(offer(3))
        XCTAssertFalse(offer(2))
        XCTAssertFalse(offer(3))
        XCTAssertTrue(offer(4))
        XCTAssertEqual(capture.events, ["1", "3", "4"])
    }
}

private final class VideoCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var history: [String] = []
    var events: [String] { lock.withLock { history } }
    func record(_ event: String) { lock.withLock { history.append(event) } }
}
