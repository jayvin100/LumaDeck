import Foundation
import XCTest
@testable import LumaDeck

final class HDRTests: XCTestCase {
    func testInBandMasteringAndContentLight() throws {
        // Unknown extended type, CLL, then a mastering block with an escaped minimum luminance.
        let display = Array(UInt8(1)...20) + [0, 0, 0, 1]
        let payload = [UInt8](arrayLiteral: 255, 5, 1, 1, 144, 4, 3, 232, 1, 144, 137, 24)
            + Array(display.prefix(20)) + [0, 0, 3, 0, 1, 128]
        let data: [UInt8] = [0, 0, 1, 78, 1] + payload + [0, 0, 1, 38, 1, 128]
        let unit = try XCTUnwrap(data.withUnsafeBytes { try HEVCAccessUnit($0) })
        XCTAssertTrue(unit.randomAccess)
        XCTAssertEqual(unit.hdr.light, Data([3, 232, 1, 144]))
        XCTAssertEqual(unit.hdr.display, Data(display))
        XCTAssertNotNil(unit.picture)
    }

    func testMalformedMetadataAndSnapshotIsolation() throws {
        func parse(_ values: [UInt8]) throws -> StaticHDR {
            let payload = [0, 0, 1, 78, 1] + values
            return try XCTUnwrap(payload.withUnsafeBytes { try HEVCAccessUnit($0) }).hdr
        }
        var first = try parse([144, 4, 1, 2, 3, 4, 128])
        let snapshot = first
        first.merge(try parse([144, 4, 5, 6, 7, 8, 128]))
        XCTAssertEqual(snapshot.light, Data([1, 2, 3, 4]))
        XCTAssertEqual(first.light, Data([5, 6, 7, 8]))
        for bytes: [UInt8] in [[137, 24, 0, 128], [144, 4, 1, 2, 3, 128], [144, 5, 1, 2, 3, 4, 5, 128], [255, 255]] {
            XCTAssertEqual(try parse(bytes), StaticHDR())
        }
    }
}
