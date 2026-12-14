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
            .next(state: state, misses: misses, route: route, sentWake: false, validation: false, allowWake: true)
        }
        XCTAssertEqual(step(1), .continueLocally)
        XCTAssertEqual(step(2), .continueLocally)
        XCTAssertEqual(step(0), .probeAgain)
        for misses in 1..<6 { XCTAssertEqual(step(0, misses), .continueLocally) }
        XCTAssertEqual(step(0, 6), .openAway)
        XCTAssertEqual(SearchStep.next(state: 0, misses: 1, route: route, sentWake: false,
                                       validation: false, allowWake: false), .openAway)
        XCTAssertEqual(step(-1), .openAway)
        route.direct = false
        XCTAssertEqual(step(0), .openAway)
        route.away = 1
        XCTAssertEqual(step(0), .continueLocally)
        XCTAssertEqual(step(-1), .continueLocally)
    }

    func testOneAwayLookupPreservesLocalStartupBudget() {
        for direct in [true, false] {
            var route = LDRoute()
            route.direct = direct
            route.index = direct ? 42 : 0
            var lookups = 0
            for misses in 0...6 {
                let step = SearchStep.next(state: 0, misses: misses, route: route, sentWake: false,
                                           validation: false, allowWake: true, triedAway: lookups > 0)
                if step == .openAway { lookups += 1 }
                XCTAssertEqual(lookups, misses == 6 ? 1 : 0)
                XCTAssertEqual(SearchStep.retryMiss(misses: misses, allowWake: true,
                                                    route: route, sentWake: false), misses < 6)
                if misses == 1 { route.index = 42; route.direct = true }
            }
            XCTAssertEqual(lookups, 1)
            XCTAssertEqual(SearchStep.next(state: 1, misses: 2, route: route, sentWake: false,
                                           validation: false, allowWake: true, triedAway: true), .continueLocally)
            XCTAssertFalse(SearchStep.retryMiss(misses: 0, allowWake: true, route: route, sentWake: true))
            XCTAssertFalse(SearchStep.retryMiss(misses: 0, allowWake: false, route: route, sentWake: false))
        }
    }

    func testNoRouteChangeAfterWakeOrDuringValidation() {
        for state: Int32 in [-1, 0, 1, 2] {
            XCTAssertEqual(SearchStep.next(state: state, misses: 6, route: LDRoute(), sentWake: true,
                                               validation: false, allowWake: true), .continueLocally)
            XCTAssertEqual(SearchStep.next(state: state, misses: 6, route: LDRoute(), sentWake: false,
                                               validation: true, allowWake: true), .continueLocally)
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

    func testRouterOverridePreservesPortAndStillRequiresPairedRouteForSave() throws {
        let text = synthetic().replacingOccurrences(of: "router.example.org", with: "100.64.1.2")
            .replacingOccurrences(of: "\n", with: "\r\n") + " # exported"
        let data = Data(text.utf8)
        XCTAssertThrowsError(try Away.routerConfiguration(data, override: ""))
        for name in ["2001:db8::1", "router.example.org"] {
            let bytes = try Away.routerConfiguration(data, override: name)
            let endpoint = name.contains(":") ? "[\(name)]:50000" : "\(name):50000"
            XCTAssertTrue(String(decoding: bytes, as: UTF8.self).contains("Endpoint = " + endpoint))
            XCTAssertNoThrow(try Away.validate(bytes, host: host))
        }
        let restricted = Data(text.replacingOccurrences(of: "0.0.0.0/0", with: "172.16.0.0/16").utf8)
        let checked = try Away.routerConfiguration(restricted, override: "2001:db8::1")
        XCTAssertThrowsError(try Away.validate(checked, host: host))
        for bad in ["::1", "fd00::1", "100.64.1.2", "192.168.1.1", "test.local", "host.example:999",
                    "host.example\nPostUp=bad", "host.example#comment", "host.example\0", "[2001:db8::1]"] {
            XCTAssertThrowsError(try Away.routerConfiguration(data, override: bad))
        }
        XCTAssertThrowsError(try Away.routerConfiguration(Data((text + "\nEndpoint=x:1").utf8), override: "host.example"))
    }

    func testRouterCheckCancellationAndAuthentication() throws {
        var count = 0
        XCTAssertThrowsError(try Away.authenticate(cancelled: { count >= 1 }) {
            count += 1
            return 0
        }) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertEqual(count, 1)
        XCTAssertThrowsError(try Away.checkRouter(Data(synthetic().utf8), cancelled: { true })) {
            XCTAssertTrue($0 is CancellationError)
        }
        for status: Int32 in [-1, 1, 2, 3, 5] {
            XCTAssertThrowsError(try Away.authenticate(cancelled: { false }, step: { status }))
        }
        for family: Int32 in [4, 6] {
            XCTAssertEqual(try Away.authenticate(cancelled: { false }, step: { family }), family)
        }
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
        XCTAssertEqual(Launch(["--check-router"], allowMeasurement: false), .checkRouter)
        for option in ["--offline", "--verify-standby", "--verify-wake-and-quit", "--import-away", "file"] {
            XCTAssertNil(Launch(["--check-router", option], allowMeasurement: true))
            XCTAssertNil(Launch([option, "--check-router"], allowMeasurement: true))
        }
        XCTAssertEqual(Launch(["--import-away"], allowMeasurement: false), .importAway)
        XCTAssertNil(Launch(["--import-away", "file"], allowMeasurement: true))
        XCTAssertNil(Launch(["--offline", "--import-away"], allowMeasurement: false))
    }
}
