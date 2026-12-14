import CTransport
import CoreImage
import CryptoKit
import Foundation
import XCTest
@testable import LumaDeck

final class AwayTests: XCTestCase {
    private let host = "192.168.84.104"

    func testLocalBeforeAwayWithBoundedMisses() {
        var route = LDRoute()
        route.index = 42
        route.direct = true
        func step(_ state: Int32, _ misses: Int = 0) -> SearchStep {
            .next(state: state, misses: misses, route: route, sentWake: false, validation: false)
        }
        XCTAssertEqual(step(1), .continueLocally)
        XCTAssertEqual(step(2), .continueLocally)
        XCTAssertEqual(step(0), .probeAgain)
        XCTAssertEqual(step(0, 1), .openAway)
        XCTAssertEqual(step(-1), .openAway)
        route.direct = false
        XCTAssertEqual(step(0), .openAway)
        route.away = 1
        XCTAssertEqual(step(0), .continueLocally)
        XCTAssertEqual(step(-1), .continueLocally)
    }

    func testNoRouteChangeAfterWakeOrDuringValidation() {
        for state: Int32 in [-1, 0, 1, 2] {
            XCTAssertEqual(SearchStep.next(state: state, misses: 6, route: LDRoute(), sentWake: true,
                                           validation: false), .continueLocally)
            XCTAssertEqual(SearchStep.next(state: state, misses: 6, route: LDRoute(), sentWake: false,
                                           validation: true), .continueLocally)
        }
    }

    func testHomeRequestUnchangedAndAwayBounded() {
        var route = LDRoute()
        route.index = 12345
        route.direct = true
        let home = StreamRequest(route: route, metered: true, retryLimit: 8000)
        XCTAssertEqual(home.kbps, 40000)
        XCTAssertEqual(home.retryLimit(frames: 1000, lost: 30, failedRepairs: 4), 40000)
        route.tunnel = true
        route.direct = false
        XCTAssertEqual(StreamRequest(route: route, metered: false, retryLimit: 40000).kbps, 20000)
        route.away = 1
        let mobile = StreamRequest(route: route, metered: true, retryLimit: 20000)
        XCTAssertEqual(mobile.path, .wireGuard)
        XCTAssertEqual(mobile.kbps, 12000)
        XCTAssertEqual(mobile.retryLimit(frames: 59, lost: 5, failedRepairs: 3), 12000)
        XCTAssertEqual(mobile.retryLimit(frames: 1000, lost: 9, failedRepairs: 1), 12000)
        XCTAssertEqual(mobile.retryLimit(frames: 1000, lost: 10, failedRepairs: 0), 9000)
        XCTAssertEqual(mobile.retryLimit(frames: 1000, lost: 0, failedRepairs: 2), 9000)
        XCTAssertEqual(StreamRequest(route: route, metered: true, retryLimit: 1).kbps, 8000)
    }

    func testSummaryOmitsNetworkIdentifiers() throws {
        var route = LDRoute()
        route.index = 12345
        route.away = 45678
        let request = StreamRequest(route: route, metered: true, retryLimit: 20000)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["path", "kbps"])
        XCTAssertEqual(object["path"] as? String, "wireGuard")
    }

    private func synthetic() -> String {
        let a = Curve25519.KeyAgreement.PrivateKey()
        let b = Curve25519.KeyAgreement.PrivateKey()
        return """
        [Interface]
        PrivateKey = \(a.rawRepresentation.base64EncodedString())
        Address = 10.32.45.89/32
        [Peer]
        PublicKey = \(b.publicKey.rawRepresentation.base64EncodedString())
        AllowedIPs = 0.0.0.0/0
        Endpoint = router.example.org:50000
        """
    }

    func testConfigurationValidationDoesNotDial() throws {
        let text = synthetic()
        let data = Data(text.utf8)
        XCTAssertNoThrow(try Away.validate(Away.configuration(data), host: host))
        XCTAssertThrowsError(try Away.validate(data, host: "localhost"))
        XCTAssertThrowsError(try Away.validate(data, host: host + "\0"))
        XCTAssertThrowsError(try Away.validate(Data(text.replacingOccurrences(of: "0.0.0.0/0", with: "172.16.0.0/16").utf8), host: host))
        XCTAssertThrowsError(try Away.validate(Data(text.replacingOccurrences(of: "router.example.org", with: "100.64.1.2").utf8), host: host)) {
            guard case Away.Problem.carrierShared = $0 else { return XCTFail("Expected CGNAT") }
        }
        XCTAssertThrowsError(try Away.validate(Data(text.replacingOccurrences(of: "router.example.org", with: "172.19.80.4").utf8), host: host)) {
            guard case Away.Problem.unavailable = $0 else { return XCTFail("Expected unreachable router") }
        }
        XCTAssertThrowsError(try Away.configuration(Data()))
        XCTAssertThrowsError(try Away.configuration(Data(repeating: 0, count: 12 * 1024 * 1024 + 1)))
    }

    func testTightlyCroppedJPEGImport() throws {
        let data = Data(synthetic().utf8)
        let generator = try XCTUnwrap(CIFilter(name: "CIQRCodeGenerator"))
        generator.setValue(data, forKey: "inputMessage")
        let code = try XCTUnwrap(generator.outputImage)
        let qr = code.transformed(by: .init(scaleX: 3, y: 3))
        let jpeg = try XCTUnwrap(CIContext().jpegRepresentation(of: qr, colorSpace: CGColorSpaceCreateDeviceRGB()))
        let decoded = try Away.configuration(jpeg)
        XCTAssertTrue(decoded == data)
    }

    func testImportIsExplicitAndDoesNotAcceptArguments() {
        XCTAssertEqual(Launch(["--import-away"], allowMeasurement: false), .importAway)
        XCTAssertNil(Launch(["--import-away", "file"], allowMeasurement: true))
        XCTAssertNil(Launch(["--offline", "--import-away"], allowMeasurement: false))
    }
}
