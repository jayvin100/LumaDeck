import CryptoKit
import Foundation
import Security

/// The PSN items are separate from both local pairing and the router peer.
/// This type never accepts a token via a URL, clipboard, file or app preference.
protocol PSNStorage: Sendable {
    func read() throws -> Data?
    func replace(_ value: Data?) throws
}

struct PSNKeychain: PSNStorage {
    /// The link and the owner's client values are independent items.
    var account = "remote-play"

    private var query: [String: Any] { [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "app.lumadeck.local.playstation",
        kSecAttrAccount as String: account,
        kSecAttrSynchronizable as String: false
    ] }

    func read() throws -> Data? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let bytes = result as? Data else { throw PSNProblem.keychain }
        return bytes
    }

    func replace(_ value: Data?) throws {
        guard let value else {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw PSNProblem.keychain }
            return
        }
        let fields: [String: Any] = [
            kSecValueData as String: value,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        var status = SecItemUpdate(query as CFDictionary, fields as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(fields) { _, replacement in replacement } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw PSNProblem.keychain }
    }
}

struct PSNDevice: Sendable {
    let uid: Data
    let name: String

    static func validate(_ list: [Self]) throws -> [Self] {
        guard !list.isEmpty else { throw PSNProblem.noDevices }
        guard list.count <= 64, Set(list.map(\.uid)).count == list.count,
              list.allSatisfy({ device in
                  device.uid.count == 32 && device.uid.contains(where: { $0 != 0 }) &&
                  !device.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                  device.name.utf8.count <= 128 &&
                  device.name.unicodeScalars.allSatisfy {
                      !CharacterSet.controlCharacters.contains($0) && !CharacterSet.newlines.contains($0)
                  }
              }) else { throw PSNProblem.invalidReply }
        let names = list.map {
            $0.name.trimmingCharacters(in: .whitespacesAndNewlines)
                .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        }
        guard Set(names).count == list.count else { throw PSNProblem.ambiguous }
        return list
    }
}

/// A short-lived handoff within LumaDeck. The refresh grant stays with the actor.
struct PSNAccess: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    let link: UUID
    let access: String
    let account, boundAccount, mac, uid: Data
    let expires: Date
    var description: String { "<private PSN connection>" }
    var debugDescription: String { description }
}

actor PSNAccount {
    typealias Present = @MainActor @Sendable (URL) async throws -> URL
    typealias Select = @MainActor @Sendable ([String]) async throws -> Int
    typealias Enumerate = @Sendable (String) async throws -> [PSNDevice]
    typealias Device = @Sendable () throws -> String

    private struct Record: Codable {
        let link: UUID
        let client, pairing, mac, account, uid: Data
        // A confirmed registration mismatch retires this selection. Retain
        // only the binding to explain why the user must make a new choice.
        var grant: PSNGrant?
        // Set by a sign-in that carried a client device identifier. A
        // grant from an earlier build lacks it and cannot open PSN play.
        var deviceSignIn: Bool?
    }

    private var api: PSNExchange?
    private var loaded: Bool
    private let send: PSNHTTP.Send
    private let store: any PSNStorage
    private let clients: (any PSNStorage)?
    private let enumerate: Enumerate
    private let device: Device
    private var active: UUID?
    private var rejected = Set<UUID>()

    /// Pass either fixed client values or the store holding the owner's.
    init(client: PSNClient?, send: @escaping PSNHTTP.Send, store: any PSNStorage,
         clients: (any PSNStorage)? = nil, device: @escaping Device = { try PSNAccount.deviceID() },
         enumerate: @escaping Enumerate) {
        api = client.map { PSNExchange(client: $0, send: send) }
        loaded = client != nil || clients == nil
        self.send = send
        self.store = store
        self.clients = clients
        self.enumerate = enumerate
        self.device = device
    }

    // Read the owner's values on first use. A launch that finds the PS5 at
    // home never opens this item.
    private func exchange() throws -> PSNExchange? {
        if !loaded {
            let client = try clients?.read().flatMap(PSNClient.init(stored:))
            api = client.map { PSNExchange(client: $0, send: send) }
            loaded = true
        }
        return api
    }

    func configured() throws -> Bool { try exchange() != nil }

    /// Save the owner's client values, or clear them. A link made with other
    /// values stops matching and needs a new sign-in.
    func configure(_ client: PSNClient?) throws {
        try clients?.replace(client?.stored)
        api = client.map { PSNExchange(client: $0, send: send) }
        loaded = true
    }

    private func begin() throws -> UUID {
        try Task.checkCancellation()
        guard active == nil else { throw PSNProblem.inProgress }
        let id = UUID()
        active = id
        return id
    }

    private func check(_ id: UUID) throws {
        try Task.checkCancellation()
        guard id == active else { throw CancellationError() }
    }

    private static func fingerprint(_ registration: Registration) -> Data {
        // A replacement registration on the same console also needs a new link.
        Data(SHA256.hash(data: registration.mac + registration.registrationKey + registration.sessionKey))
    }

    func link(_ registration: Registration, present: Present, select: Select) async throws {
        guard registration.valid else { throw PSNProblem.wrongConsole }
        let id = try begin()
        defer { if active == id { active = nil } }
        guard let api = try exchange() else { throw PSNProblem.configuration }
        let flow = try PSNAuthorization(client: api.client, device: device())
        let returned = try await present(flow.url)
        try check(id)
        let grant = try await api.redeem(flow.exchange(returned))
        try check(id)
        let account = try await api.account(for: grant)
        try check(id)
        let devices = try await enumerate(grant.access)
        try check(id)
        let options = try PSNDevice.validate(devices)
        // A console request can wake it. Require explicit confirmation of
        // the intended account device even if the list has only one entry.
        let index = try await select(options.map(\.name))
        try check(id)
        guard options.indices.contains(index) else { throw PSNProblem.cancelled }
        guard grant.expires.timeIntervalSinceNow > 60 else { throw PSNProblem.signInAgain }
        let bytes = try JSONEncoder().encode(Record(link: UUID(), client: api.client.fingerprint,
            pairing: Self.fingerprint(registration), mac: registration.mac, account: account,
            uid: options[index].uid, grant: grant, deviceSignIn: true))
        try check(id)
        try store.replace(bytes)
        rejected.removeAll()
    }

    /// Called only on an eligible local miss. Never presents an interactive
    /// login, starts a console or changes local pairing.
    func access(for registration: Registration, now: Date = Date(), renew: Bool = false,
                inspecting: Bool = false) async throws -> PSNAccess? {
        guard registration.valid else { throw PSNProblem.wrongConsole }
        let id = try begin()
        defer { if active == id { active = nil } }
        guard let api = try exchange(), let bytes = try store.read() else { return nil }
        guard bytes.count <= 32_768, var record = try? JSONDecoder().decode(Record.self, from: bytes),
              record.client == api.client.fingerprint,
              record.uid.count == 32, record.uid.contains(where: { $0 != 0 }),
              record.account.count == 8, record.account.contains(where: { $0 != 0 }) else {
            throw PSNProblem.signInAgain
        }
        guard let current = record.grant, !rejected.contains(record.link),
              record.mac == registration.mac, record.pairing == Self.fingerprint(registration)
        else { throw PSNProblem.wrongConsole }
        // Only the console-free check may examine a link without the mark.
        guard current.valid, inspecting || record.deviceSignIn == true else { throw PSNProblem.signInAgain }
        try check(id)
        var grant = current
        let account: Data
        do {
            guard !renew, current.expires.timeIntervalSince(now) > 60 else { throw PSNProblem.accessExpired }
            account = try await api.account(for: current)
        } catch PSNProblem.accessExpired {
            try check(id)
            grant = try await api.redeem(api.client.renewal(current.refresh), replacing: current, now: now)
            // Only commit a complete reply to the still-current binding. Stop
            // may cancel the connection while the service rotates the grant.
            // Removal or a new selection supersedes even a completed reply.
            guard active == id, try store.read() == bytes else { throw CancellationError() }
            record.grant = grant
            try store.replace(JSONEncoder().encode(record))
            try check(id)
            account = try await api.account(for: grant)
        }
        try check(id)
        guard record.account == account else { throw PSNProblem.signInAgain }
        return PSNAccess(link: record.link, access: grant.access, account: account, boundAccount: record.account,
                         mac: record.mac, uid: record.uid, expires: grant.expires)
    }

    /// For `--check-psn`. Whether the saved link's sign-in carried a device identifier.
    func deviceSignIn() throws -> Bool {
        guard let bytes = try store.read(), let record = try? JSONDecoder().decode(Record.self, from: bytes) else { return false }
        return record.deviceSignIn == true
    }

    /// For `--check-psn`. Field and permission names only.
    func describe(_ access: String) async throws -> (fields: [String], permissions: [String], subAccount: Bool?) {
        guard let api = try exchange() else { throw PSNProblem.configuration }
        return try await api.describe(access)
    }

    /// Called after join, only if registration positively identified another
    /// console. A late teardown must never revoke a subsequent explicit link.
    func reject(_ link: UUID) throws {
        rejected.insert(link)
        guard let bytes = try store.read(), bytes.count <= 32_768,
              var record = try? JSONDecoder().decode(Record.self, from: bytes),
              record.link == link, record.grant != nil else { return }
        active = nil
        record.grant = nil
        try store.replace(JSONEncoder().encode(record))
    }

    /// Forget the link and any client values the owner entered.
    func remove() throws {
        try Task.checkCancellation()
        active = nil
        try store.replace(nil)
        rejected.removeAll()
        if clients != nil { try configure(nil) }
    }
}
