import CTransport
import Foundation
import Security

extension Registration {
    var valid: Bool {
        !host.utf8.contains(0) && ld_valid_host(host) && mac.count == 6 &&
        registrationKey.count == 16 && sessionKey.count == 16
    }
}

// Only Link Device or an explicitly requested, verified local adoption writes this item.
enum Pairing {
    enum Problem: Error { case invalid, refused, keychain }
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "app.lumadeck.local.registration",
        kSecAttrAccount as String: "local-console",
        kSecAttrSynchronizable as String: false
    ]

    static func load() throws -> Registration? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data,
              let registration = try? JSONDecoder().decode(Registration.self, from: data),
              registration.valid else { throw Problem.keychain }
        return registration
    }

    static func save(_ registration: Registration) throws {
        guard registration.valid else { throw Problem.invalid }
        let attributes: [String: Any] = [
            kSecValueData as String: try JSONEncoder().encode(registration),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(attributes) { _, value in value } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Problem.keychain }
    }

    static func link(host: String, account: String, code: String, cancellation: PairCancellation) throws -> Registration {
        guard !host.utf8.contains(0), ld_valid_host(host),
              let bytes = Data(base64Encoded: account), bytes.count == 8,
              code.utf8.count == 8, code.utf8.allSatisfy({ (48...57).contains($0) }),
              let pin = UInt32(code) else { throw Problem.invalid }
        var mac = [UInt8](repeating: 0, count: 6)
        var reg = [UInt8](repeating: 0, count: 16)
        var key = reg
        let linked = withExtendedLifetime(cancellation) {
            ld_pair(host, Array(bytes), pin, &mac, &reg, &key, Unmanaged.passUnretained(cancellation).toOpaque(),
                    { Unmanaged<PairCancellation>.fromOpaque($0!).takeUnretainedValue().cancelled })
        }
        guard linked && !cancellation.cancelled else { throw Problem.refused }
        return Registration(host: host, mac: Data(mac), registrationKey: Data(reg), sessionKey: Data(key))
    }
}
