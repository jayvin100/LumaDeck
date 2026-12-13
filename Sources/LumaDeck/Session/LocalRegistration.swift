import Foundation
import CTransport

/// One-time, explicit compatibility with a local PS5 Remote installation.
/// No bulk import and no writes to the original preferences. Only read the
/// registration belonging to the requested console. Never import the login PIN.
enum LocalRegistration {
    enum Failure: Error { case incompatible, ambiguous, missing, address }
    static func matching(host: String, name: String) throws -> Registration {
        try matching(host: host, name: name) { key in
            CFPreferencesCopyAppValue(key as CFString, "com.ps5remote.PS5Remote" as CFString)
        }
    }

    static func matching(host: String, name: String, read: (String) -> Any?) throws -> Registration {
        guard !host.utf8.contains(0), ld_valid_host(host), !name.isEmpty else { throw Failure.address }
        guard let count = read("registered_hosts.size") as? Int, (1...32).contains(count)
        else { throw Failure.missing }
        let entries = (1...count).map { "registered_hosts.\($0)." }.filter {
            read($0 + "server_nickname") as? String == name && read($0 + "target") as? Int == 1_000_100
        }
        guard entries.count == 1, let entry = entries.first else { throw Failure.ambiguous }
        guard let mac = read(entry + "server_mac") as? Data, mac.count == 6,
              let auth = read(entry + "rp_regist_key") as? Data, auth.count == 16,
              let session = read(entry + "rp_key") as? Data, session.count == 16
        else { throw Failure.incompatible }
        return Registration(host: host, mac: mac, registrationKey: auth, sessionKey: session)
    }
}
