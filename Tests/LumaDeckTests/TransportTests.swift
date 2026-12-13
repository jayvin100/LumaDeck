import CTransport
import XCTest

/// All inputs are synthetic. No test starts a session or performs discovery.
final class TransportTests: XCTestCase {
    func testCanonicalPrivateIPv4Only() {
        for host in ["10.23.4.5", "172.16.0.1", "172.31.12.254", "192.168.1.3"] {
            XCTAssertTrue(ld_valid_host(host), host)
        }
        for host in ["", "console.local", "localhost", "::1", "127.0.0.1", "169.254.1.1",
                     "172.15.0.1", "172.32.0.1", "192.169.1.1", "10.0.0.255", "10.0.0.0",
                     "010.0.0.1", "10.0.1", "10.0.0.9:80", " 10.0.0.1", "10.0.0.1\n"] {
            XCTAssertFalse(ld_valid_host(host), host)
        }
        XCTAssertFalse(ld_valid_host(nil))
    }

    func testExactIdentityRequiredBeforeWakeOrPlay() {
        let mac: [UInt8] = [0x02, 0xab, 0xcd, 0xef, 0x01, 0x23]
        XCTAssertEqual(ld_host_state("02aBcDeF0123", mac, false), 1)
        XCTAssertEqual(ld_host_state("02ABCDEF0123", mac, true), 2)
        for id in ["", "02abcdef012", "02abcdef01234", "02abcdef0124",
                   "02abcdef01g3", "02:ab:cd:ef:01:23"] {
            XCTAssertEqual(ld_host_state(id, mac, true), -1)
            XCTAssertEqual(ld_host_state(id, mac, false), -1)
        }
        XCTAssertEqual(ld_host_state(nil, mac, false), -1)
        XCTAssertEqual(ld_host_state("02abcdef0123", nil, true), -1)
    }

    func testInvalidHostLeavesPairingOutputsUntouched() {
        let account = [UInt8](repeating: 0, count: 8)
        var mac = [UInt8](repeating: 1, count: 6)
        var registration = [UInt8](repeating: 2, count: 16)
        var key = [UInt8](repeating: 3, count: 16)
        let result = ld_pair("", account, 0, &mac, &registration, &key, nil, nil)
        XCTAssertFalse(result)
        XCTAssertEqual(mac, .init(repeating: 1, count: 6))
        XCTAssertEqual(registration, .init(repeating: 2, count: 16))
        XCTAssertEqual(key, .init(repeating: 3, count: 16))
    }
}
