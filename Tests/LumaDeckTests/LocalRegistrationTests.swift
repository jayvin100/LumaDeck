import XCTest
@testable import LumaDeck

final class LocalRegistrationTests: XCTestCase {
    func testSelectiveCompatibility() throws {
        var values: [String: Any] = ["registered_hosts.size": 2,
            "registered_hosts.1.server_nickname": "another",
            "registered_hosts.2.server_nickname": "fixture",
            "registered_hosts.2.target": 1_000_100, "registered_hosts.2.server_mac": Data(repeating: 0, count: 6),
            "registered_hosts.2.rp_regist_key": Data(repeating: 1, count: 16),
            "registered_hosts.2.rp_key": Data(repeating: 2, count: 16)]
        var keys: [String] = []
        func attempt() throws -> Registration {
            try LocalRegistration.matching(host: "10.10.9.8", name: "fixture") { key in
                keys.append(key)
                return values[key]
            }
        }
        XCTAssertTrue(try attempt().valid)
        XCTAssertFalse(keys.contains { $0.contains("console_pin") || $0.contains(".1.rp_") })
        values["registered_hosts.1.server_nickname"] = "fixture"
        values["registered_hosts.1.target"] = 1_000_100
        keys.removeAll()
        XCTAssertThrowsError(try attempt())
        XCTAssertFalse(keys.contains { $0.contains("rp_key") })
        values["registered_hosts.1.target"] = 1
        values["registered_hosts.2.server_mac"] = Data()
        XCTAssertThrowsError(try attempt())
    }
    func testNoPreferenceReadsOnPublicOrMissingAddress() {
        for host in ["", "example.com", "203.0.113.3"] {
            XCTAssertThrowsError(try LocalRegistration.matching(host: host, name: "fixture") { _ in
                XCTFail("Unexpected settings lookup")
                return nil
            })
        }
    }
}
