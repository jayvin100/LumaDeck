import Foundation

/// Only the client's two HTTPS endpoints can receive credential requests.
/// Do not follow redirects, persist responses, use cookies or propagate a URL
/// or service-supplied description as an error.
final class PSNHTTP: NSObject, URLSessionTaskDelegate, Sendable {
    typealias Send = @Sendable (URLRequest) async throws -> (status: Int, data: Data)

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    static func send(_ request: URLRequest) async throws -> (status: Int, data: Data) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 12
        configuration.timeoutIntervalForResource = 20
        let session = URLSession(configuration: configuration, delegate: PSNHTTP(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.url == request.url,
              http.expectedContentLength <= 65_536 else { throw PSNProblem.invalidReply }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 65_536 else { throw PSNProblem.invalidReply }
            data.append(byte)
        }
        return (http.statusCode, data)
    }
}

struct PSNGrant: Codable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    let access: String
    let refresh: String
    let expires: Date
    var description: String { "<private PSN grant>" }
    var debugDescription: String { description }

    var valid: Bool {
        // Bearer credentials will also cross a C string boundary.
        (1...8192).contains(access.utf8.count) && (1...8192).contains(refresh.utf8.count) &&
            access.utf8.allSatisfy { (33...126).contains($0) } &&
            refresh.utf8.allSatisfy { (33...126).contains($0) } && expires.timeIntervalSince1970.isFinite
    }
}

struct PSNExchange: Sendable {
    let client: PSNClient
    let send: PSNHTTP.Send
    private struct Failure: Decodable { let error: String }

    private func json<T: Decodable>(_ request: URLRequest, _ type: T.Type, renewal: Bool = false) async throws -> T {
        try Task.checkCancellation()
        let reply: (status: Int, data: Data)
        do { reply = try await send(request) }
        catch {
            try Task.checkCancellation()
            throw PSNProblem.unavailable
        }
        // A completed renewal may already have invalidated the old grant.
        // Return a valid replacement to the actor before stopping the lookup.
        if !renewal || reply.status != 200 { try Task.checkCancellation() }
        guard reply.data.count <= 65_536 else { throw PSNProblem.invalidReply }
        // Only a refused account lookup is eligible for one renewal. A
        // rejected refresh or an insufficient scope must never loop.
        if request.url != client.token, [400, 401, 404].contains(reply.status) { throw PSNProblem.accessExpired }
        // The token endpoint refuses unknown client values before any grant.
        if reply.status == 401 { throw PSNProblem.client }
        if reply.status == 403 { throw PSNProblem.signInAgain }
        if reply.status == 400 {
            switch (try? JSONDecoder().decode(Failure.self, from: reply.data))?.error {
            case "invalid_grant": throw PSNProblem.signInAgain
            case "invalid_client": throw PSNProblem.client
            default: throw PSNProblem.rejected
            }
        }
        guard reply.status == 200 else { throw PSNProblem.unavailable }
        guard let value = try? JSONDecoder().decode(type, from: reply.data) else { throw PSNProblem.invalidReply }
        return value
    }

    private struct Reply: Decodable {
        let access_token: String
        let token_type, refresh_token: String?
        let expires_in: Int
    }

    func redeem(_ request: URLRequest, replacing prior: PSNGrant? = nil, now: Date = Date()) async throws -> PSNGrant {
        guard request.httpMethod == "POST", request.url == client.token else { throw PSNProblem.configuration }
        let reply = try await json(request, Reply.self, renewal: prior != nil)
        // The reference client reads only the two values and their lifetime.
        // A grant without Remote Play permission fails at the device list.
        guard (reply.token_type ?? "bearer").lowercased() == "bearer", (61...31_536_000).contains(reply.expires_in),
              let refresh = reply.refresh_token ?? prior?.refresh else { throw PSNProblem.invalidReply }
        let grant = PSNGrant(access: reply.access_token, refresh: refresh,
                             expires: now.addingTimeInterval(Double(reply.expires_in)))
        guard grant.valid else { throw PSNProblem.invalidReply }
        return grant
    }

    /// What PlayStation recorded for a grant: the reply's field names and its
    /// permission names. Neither identifies the account. Used by `--check-psn`.
    func describe(_ access: String) async throws -> (fields: [String], permissions: [String], subAccount: Bool?) {
        struct Name: CodingKey {
            let stringValue: String
            var intValue: Int? { nil }
            init?(stringValue: String) { self.stringValue = stringValue }
            init?(intValue: Int) { nil }
        }
        struct Description: Decodable {
            let fields, permissions: [String]
            let subAccount: Bool?
            init(from decoder: Decoder) throws {
                let values = try decoder.container(keyedBy: Name.self)
                fields = values.allKeys.map(\.stringValue).sorted()
                subAccount = Name(stringValue: "is_sub_account").flatMap { try? values.decode(Bool.self, forKey: $0) }
                var found = [String]()
                for key in values.allKeys where key.stringValue == "scopes" || key.stringValue == "scope" {
                    if let text = try? values.decode(String.self, forKey: key) {
                        found += text.split(whereSeparator: { $0 == " " || $0 == "," }).map(String.init)
                    } else if let list = try? values.decode([String].self, forKey: key) { found += list }
                }
                permissions = found.sorted()
            }
        }
        let reply = try await json(client.identity(access), Description.self)
        return (reply.fields, reply.permissions, reply.subAccount)
    }

    /// Resolve the signed-in account from the token endpoint's grant description.
    /// libchiaki needs the eight little-endian bytes, independently of console UID.
    func account(for grant: PSNGrant) async throws -> Data {
        struct Identity: Decodable { let user_id: String }
        guard grant.valid else { throw PSNProblem.invalidReply }
        let value = try await json(client.identity(grant.access), Identity.self).user_id
        guard value.utf8.allSatisfy({ (48...57).contains($0) }), value.utf8.count <= 20,
              let number = UInt64(value), number > 0 else { throw PSNProblem.invalidReply }
        return withUnsafeBytes(of: number.littleEndian) { Data($0) }
    }
}
