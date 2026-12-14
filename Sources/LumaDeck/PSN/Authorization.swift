import CryptoKit
import Foundation

/// The Remote Play client that chiaki-ng signs in with. The owner enters its
/// two values once in the app. They stay in Keychain on this Mac and never
/// enter Git, the bundle, a preference, a log or a diagnostic.
struct PSNClient: Sendable, Equatable {
    let id, secret: String
    let authorize, token: URL
    static let redirect = "https://remoteplay.dl.playstation.net/remoteplay/redirect"
    static let permissions = [
        "psn:clientapp", "referenceDataService:countryConfig.read",
        "pushNotification:webSocket.desktop.connect", "sessionManager:remotePlaySession.system.update"
    ]

    init(id: String, secret: String, authorize: URL, token: URL) {
        self.id = id
        self.secret = secret
        self.authorize = authorize
        self.token = token
    }

    /// PlayStation's sign-in endpoints, as chiaki-ng uses them.
    init?(id: String, secret: String) {
        func usable(_ value: String) -> Bool {
            (1...256).contains(value.utf8.count) && value.utf8.allSatisfy { (33...126).contains($0) }
        }
        // Basic authentication separates the two values with a colon.
        guard usable(id), usable(secret), !id.contains(":") else { return nil }
        self.init(id: id, secret: secret,
                  authorize: URL(string: "https://auth.api.sonyentertainmentnetwork.com/2.0/oauth/authorize")!,
                  token: URL(string: "https://auth.api.sonyentertainmentnetwork.com/2.0/oauth/token")!)
    }

    /// Accept typed values with stray quotes, spaces or a trailing semicolon.
    static func clean(_ value: String) -> String {
        value.trimmingCharacters(in: CharacterSet(charactersIn: "\"';").union(.whitespacesAndNewlines))
    }

    /// Read both values from chiaki-ng's `psnaccountid.h`, or from its two
    /// definition lines. Never log the text or report which part was missing.
    static func parse(_ text: String) -> Self? {
        guard text.utf8.count <= 1_048_576,
              let id = text.firstMatch(of: #/\bCLIENT_ID\s*=\s*"([^"\n]*)"/#)?.1,
              let secret = text.firstMatch(of: #/\bCLIENT_SECRET\s*=\s*"([^"\n]*)"/#)?.1 else { return nil }
        return Self(id: String(id), secret: String(secret))
    }

    private struct Stored: Codable { let id, secret: String }

    var stored: Data { (try? JSONEncoder().encode(Stored(id: id, secret: secret))) ?? Data() }

    init?(stored: Data) {
        guard stored.count <= 4096, let value = try? JSONDecoder().decode(Stored.self, from: stored) else { return nil }
        self.init(id: value.id, secret: value.secret)
    }

    /// Identifies the client a link was made with. Never includes the secret.
    var fingerprint: Data {
        Data(SHA256.hash(data: Data([id, authorize.absoluteString, token.absoluteString,
                                     Self.redirect].joined(separator: "\n").utf8)))
    }
}

enum PSNProblem: Error {
    case configuration, client, cancelled, rejected, invalidReply, unavailable, signInAgain, keychain
    case wrongConsole, noDevices, ambiguous, inProgress, accessExpired, setupFailed

    var message: String {
        switch self {
        case .configuration: return "Set up PSN sign-in in Away from Home first."
        case .client: return "PlayStation didn’t accept the app values. Sign in again to re-enter them."
        case .cancelled: return "PSN sign-in cancelled."
        case .rejected: return "PlayStation sign-in was declined."
        case .invalidReply: return "Couldn’t verify the PlayStation response."
        case .unavailable: return "Couldn’t reach PlayStation. Check your connection and try again."
        case .setupFailed: return "PlayStation didn’t open the away connection. Choose Connect to try again."
        case .signInAgain, .accessExpired: return "Sign in to PSN again in Away from Home."
        case .keychain: return "Couldn’t access the PlayStation sign-in in Keychain."
        case .wrongConsole: return "The linked PS5 changed. Set up PlayStation access again."
        case .noDevices: return "No PS5 with Remote Play enabled was found for this account."
        case .ambiguous: return "Give your PS5 consoles distinct names before linking one."
        case .inProgress: return "A PlayStation request is already in progress."
        }
    }
}

private extension UInt8 {
    var isHexDigit: Bool { (48...57).contains(self) || (65...70).contains(self) || (97...102).contains(self) }
}

private let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

private func encodedFields(_ fields: [(String, String)]) -> String {
    // Percent-encode each value, including literal '+' and '&'. Leave ':' and
    // '/' as the reference client sends them.
    let allowed = unreserved.union(CharacterSet(charactersIn: ":/"))
    return fields.map { key, value in
        key + "=" + value.addingPercentEncoding(withAllowedCharacters: allowed)!
    }.joined(separator: "&")
}

/// A single browser round trip. Never log the URL or the one-time code.
final class PSNAuthorization {
    let url: URL
    private let client: PSNClient
    private var used = false
    private let deadline: ContinuousClock.Instant

    /// `device` is a new client device identifier from the library. The
    /// reference client ends its sign-in address with one. PlayStation
    /// refuses the away notification channel to a grant issued without it.
    init(client: PSNClient, device: String, now: ContinuousClock.Instant = .now) throws {
        guard (1...128).contains(device.utf8.count), device.utf8.allSatisfy({ $0.isHexDigit }) else {
            throw PSNProblem.configuration
        }
        self.client = client
        deadline = now.advanced(by: .seconds(600))
        var request = URLComponents(url: client.authorize, resolvingAgainstBaseURL: false)
        request?.percentEncodedQuery = encodedFields([
            ("service_entity", "urn:service-entity:psn"), ("response_type", "code"), ("client_id", client.id),
            ("redirect_uri", PSNClient.redirect), ("scope", PSNClient.permissions.joined(separator: " ")),
            ("request_locale", "en_US"), ("ui", "pr"), ("service_logo", "ps"), ("layout_type", "popup"),
            ("smcid", "remoteplay"), ("prompt", "always"), ("PlatformPrivacyWs1", "minimal"), ("duid", device)
        ])
        guard let url = request?.url else { throw PSNProblem.configuration }
        self.url = url
    }

    /// PlayStation ends sign-in on its own Remote Play page. That address
    /// carries the one-time code and is the only accepted reply.
    static func code(in callback: URL) throws -> String {
        guard callback.absoluteString.utf8.count <= 8192,
              callback.absoluteString.hasPrefix(PSNClient.redirect + "?"),
              let parts = URLComponents(url: callback, resolvingAgainstBaseURL: false), parts.fragment == nil,
              let query = parts.percentEncodedQuery else { throw PSNProblem.invalidReply }
        var response = URLComponents()
        response.percentEncodedQuery = query.replacingOccurrences(of: "+", with: "%20")
        let fields = response.queryItems ?? []
        let names = fields.map(\.name)
        guard Set(names).count == names.count, !names.contains("access_token"),
              !names.contains("refresh_token"), !names.contains("id_token") else { throw PSNProblem.invalidReply }
        if names.contains("error") {
            guard !names.contains("code") else { throw PSNProblem.invalidReply }
            throw PSNProblem.rejected
        }
        guard let code = fields.first(where: { $0.name == "code" })?.value,
              (1...4096).contains(code.utf8.count), code.utf8.allSatisfy({ (33...126).contains($0) })
        else { throw PSNProblem.invalidReply }
        return code
    }

    func exchange(_ callback: URL, now: ContinuousClock.Instant = .now) throws -> URLRequest {
        guard !used else { throw PSNProblem.invalidReply }
        used = true
        guard now < deadline else { throw PSNProblem.invalidReply }
        return client.post([("grant_type", "authorization_code"), ("code", try Self.code(in: callback))])
    }
}

extension PSNClient {
    private var basic: String { "Basic " + Data((id + ":" + secret).utf8).base64EncodedString() }

    fileprivate func post(_ fields: [(String, String)]) -> URLRequest {
        var request = URLRequest(url: token)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(basic, forHTTPHeaderField: "Authorization")
        request.httpBody = Data(encodedFields(fields + [("scope", Self.permissions.joined(separator: " ")),
                                                        ("redirect_uri", Self.redirect)]).utf8)
        return request
    }

    func renewal(_ refresh: String) -> URLRequest {
        post([("grant_type", "refresh_token"), ("refresh_token", refresh)])
    }

    /// The token endpoint describes a grant at a path ending in its access value.
    func identity(_ access: String) -> URLRequest {
        let name = access.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
        var request = URLRequest(url: URL(string: token.absoluteString + "/" + name) ?? token)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(basic, forHTTPHeaderField: "Authorization")
        return request
    }
}
