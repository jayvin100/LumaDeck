import AppKit
import CryptoKit
import XCTest
@testable import LumaDeck

// All names, grants and endpoints here are generated or reserved for tests.
// The browser, network, account store and console never participate.
enum PSNFixture {
    static let client = PSNClient(id: "offline-test", secret: "offline/secret+1",
                                  authorize: URL(string: "https://example.invalid/login")!,
                                  token: URL(string: "https://example.invalid/token")!)
    static let device = "0000000700410080" + String(repeating: "5a", count: 16)
    static let basic = "Basic " + Data("offline-test:offline/secret+1".utf8).base64EncodedString()
    static func query(_ url: URL) -> [String: String] {
        Dictionary(uniqueKeysWithValues: URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.map {
            ($0.name, $0.value!)
        })
    }

    static func callback(_ url: URL) -> URL {
        URL(string: PSNClient.redirect + "?code=one%2Btime%2F%26%3D&cid=synthetic")!
    }

    static func fields(_ request: URLRequest) -> [String: String] {
        query(URL(string: "https://example.invalid/?" + String(decoding: request.httpBody!, as: UTF8.self))!)
    }
}

private final class MemoryStore: PSNStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var value: Data?
    func read() -> Data? { lock.withLock { value } }
    func replace(_ bytes: Data?) { lock.withLock { value = bytes } }
}

final class PSNAuthorizationTests: XCTestCase {
    func testClientValuesAreValidatedParsedAndStoredWithoutTheSecretInTheFingerprint() throws {
        let client = try XCTUnwrap(PSNClient(id: "synthetic-id", secret: "synthetic-secret"))
        XCTAssertTrue(client.authorize.host() == client.token.host() && client.authorize.scheme == "https")
        XCTAssertTrue(client.authorize != client.token)
        for (id, secret) in [("", "x"), ("x", ""), ("a:b", "x"), ("a b", "x"), ("x", "a\nb"), ("é", "x"),
                             (String(repeating: "x", count: 257), "x")] {
            XCTAssertNil(PSNClient(id: id, secret: secret))
        }
        XCTAssertEqual(PSNClient.clean("  \"synthetic-id\";\n"), "synthetic-id")
        let header = """
        namespace PSNAuth {
            static const QString CLIENT_ID = "synthetic-id";
            static const QString CLIENT_SECRET = "synthetic-secret";
            static const QString TOKEN_URL = "https://example.invalid/token";
        }
        """
        XCTAssertEqual(PSNClient.parse(header), client)
        for text in ["", "CLIENT_ID = \"only\"", "CLIENT_SECRET = \"only\"", "MY_CLIENT_ID = \"a\" CLIENT_SECRET = \"b\"",
                     "CLIENT_ID = \"a b\"; CLIENT_SECRET = \"c\"", "CLIENT_ID = \"a\nCLIENT_SECRET = \"b\""] {
            XCTAssertNil(PSNClient.parse(text))
        }
        XCTAssertEqual(PSNClient(stored: client.stored), client)
        XCTAssertNil(PSNClient(stored: Data("{}".utf8)))
        XCTAssertNil(PSNClient(stored: Data(repeating: 0x20, count: 4097)))
        let other = try XCTUnwrap(PSNClient(id: "synthetic-id", secret: "another-secret"))
        XCTAssertEqual(client.fingerprint, other.fingerprint)
        XCTAssertNotEqual(client.fingerprint, try XCTUnwrap(PSNClient(id: "other-id", secret: "synthetic-secret")).fingerprint)
    }

    func testOwnerSuppliedValuesLoadOnFirstUseAndForgetRemovesThem() async throws {
        let values = MemoryStore(), links = MemoryStore()
        let local = Registration(host: [10, 0, 0, 42].map(String.init).joined(separator: "."), mac: Data(repeating: 1, count: 6),
                                 registrationKey: Data(repeating: 2, count: 16), sessionKey: Data(repeating: 3, count: 16))
        func account() -> PSNAccount {
            PSNAccount(client: nil, send: { _ in throw URLError(.notConnectedToInternet) }, store: links,
                       clients: values) { _ in [] }
        }
        let first = account()
        var ready = try await first.configured()
        XCTAssertFalse(ready)
        let unlinked = try await first.access(for: local)
        XCTAssertNil(unlinked)
        do {
            try await first.link(local, present: { _ in XCTFail("No browser before setup"); throw PSNProblem.cancelled },
                                 select: { _ in 0 })
            XCTFail("Sign-in needs client values")
        } catch PSNProblem.configuration {}
        let client = try XCTUnwrap(PSNClient(id: "synthetic-id", secret: "synthetic-secret"))
        try await first.configure(client)
        XCTAssertEqual(values.read().flatMap(PSNClient.init(stored:)), client)
        let reopened = account()
        ready = try await reopened.configured()
        XCTAssertTrue(ready)
        try await reopened.remove()
        XCTAssertNil(values.read())
        ready = try await reopened.configured()
        XCTAssertFalse(ready)
        values.replace(Data("not-json".utf8))
        ready = try await account().configured()
        XCTAssertFalse(ready)
    }

    func testLoginURLMatchesTheReferenceClientAndTheCallbackIsSingleUse() throws {
        let login = try PSNAuthorization(client: PSNFixture.client, device: PSNFixture.device)
        XCTAssertTrue(login.url.absoluteString.hasPrefix("https://example.invalid/login?service_entity=urn:service-entity:psn&"))
        let fields = PSNFixture.query(login.url)
        XCTAssertEqual(fields, [
            "service_entity": "urn:service-entity:psn", "response_type": "code", "client_id": "offline-test",
            "redirect_uri": PSNClient.redirect, "scope": PSNClient.permissions.joined(separator: " "),
            "request_locale": "en_US", "ui": "pr", "service_logo": "ps", "layout_type": "popup",
            "smcid": "remoteplay", "prompt": "always", "PlatformPrivacyWs1": "minimal", "duid": PSNFixture.device
        ])
        // The reference client appends the device identifier last.
        XCTAssertTrue(login.url.absoluteString.hasSuffix("&PlatformPrivacyWs1=minimal&duid=" + PSNFixture.device))
        for bad in ["", "not-hex", String(repeating: "a", count: 129), PSNFixture.device + "&x=1"] {
            XCTAssertThrowsError(try PSNAuthorization(client: PSNFixture.client, device: bad))
        }
        XCTAssertFalse(login.url.absoluteString.contains("offline/secret"))
        let callback = PSNFixture.callback(login.url)
        let request = try login.exchange(callback)
        XCTAssertTrue(request.url == PSNFixture.client.token && request.url?.query() == nil)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), PSNFixture.basic)
        XCTAssertEqual(request.httpMethod, "POST")
        let post = PSNFixture.fields(request)
        XCTAssertEqual(Set(post.keys), ["code", "grant_type", "redirect_uri", "scope"])
        XCTAssertEqual(post["redirect_uri"], PSNClient.redirect)
        XCTAssertEqual(post["scope"], PSNClient.permissions.joined(separator: " "))
        XCTAssertEqual(post["grant_type"], "authorization_code")
        XCTAssertTrue(post["code"] == "one+time/&=")
        XCTAssertFalse(String(decoding: request.httpBody!, as: UTF8.self).contains("secret"))
        XCTAssertThrowsError(try login.exchange(callback))
        let renewal = PSNFixture.client.renewal("refresh+/&=")
        XCTAssertEqual(renewal.value(forHTTPHeaderField: "Authorization"), PSNFixture.basic)
        XCTAssertEqual(PSNFixture.fields(renewal), ["grant_type": "refresh_token", "refresh_token": "refresh+/&=",
                                                    "redirect_uri": PSNClient.redirect,
                                                    "scope": PSNClient.permissions.joined(separator: " ")])
        let identity = PSNFixture.client.identity("access/+ value")
        XCTAssertEqual(identity.url?.absoluteString, "https://example.invalid/token/access%2F%2B%20value")
        XCTAssertEqual(identity.value(forHTTPHeaderField: "Authorization"), PSNFixture.basic)
        XCTAssertNil(identity.httpBody)
    }

    func testMalformedAndExpiredCallbacksConsumeTheRequest() throws {
        let redirects = ["http://remoteplay.dl.playstation.net/remoteplay/redirect",
                         "https://remoteplay.dl.playstation.net.example.invalid/remoteplay/redirect",
                         PSNClient.redirect + "/more", PSNClient.redirect + "%2F", "app.lumadeck.local:/psn/callback"]
        for redirect in redirects {
            let login = try PSNAuthorization(client: PSNFixture.client, device: PSNFixture.device)
            let wrong = PSNFixture.callback(login.url).absoluteString.replacingOccurrences(of: PSNClient.redirect, with: redirect)
            XCTAssertNil(PSNBrowser.address(wrong))
            XCTAssertThrowsError(try login.exchange(URL(string: wrong)!))
        }
        for query in ["cid=only", "code=", "code=x&code=y", "code=x&%63ode=y", "code=x#error", "code=x&error=denied",
                      "code=x&access_token=x", "code=%00", "code=abc+def", "code=" + String(repeating: "x", count: 4097)] {
            let login = try PSNAuthorization(client: PSNFixture.client, device: PSNFixture.device)
            XCTAssertNil(PSNBrowser.address(PSNClient.redirect + "?" + query))
            XCTAssertThrowsError(try login.exchange(URL(string: PSNClient.redirect + "?" + query)!))
            XCTAssertThrowsError(try login.exchange(PSNFixture.callback(login.url)))
        }
        let now = ContinuousClock.now
        let login = try PSNAuthorization(client: PSNFixture.client, device: PSNFixture.device, now: now)
        XCTAssertThrowsError(try login.exchange(PSNFixture.callback(login.url), now: now.advanced(by: .seconds(600))))
        XCTAssertEqual(PSNBrowser.address("  " + PSNClient.redirect + "?code=abc123&cid=synthetic\n")?.absoluteString,
                       PSNClient.redirect + "?code=abc123&cid=synthetic")
        XCTAssertNil(PSNBrowser.address(""))
        XCTAssertNil(PSNBrowser.address("https://example.invalid/login?code=abc"))
    }

    func testSignInDenialDoesNotPropagateServiceDescription() throws {
        let login = try PSNAuthorization(client: PSNFixture.client, device: PSNFixture.device)
        let query = "error=denied&error_description=opaque"
        XCTAssertThrowsError(try login.exchange(URL(string: PSNClient.redirect + "?" + query)!)) {
            guard case PSNProblem.rejected = $0 else { return XCTFail("Wrong rejection") }
            XCTAssertFalse(PSNProblem.rejected.message.contains("opaque"))
        }
    }

    func testExchangeValidatesTheGrantAndReportsRefusedClientValues() async throws {
        let client = PSNFixture.client
        let login = try PSNAuthorization(client: client, device: PSNFixture.device)
        let request = try login.exchange(PSNFixture.callback(login.url))
        let valid: [String: Any] = ["access_token": UUID().uuidString, "refresh_token": UUID().uuidString,
                                    "expires_in": 3600, "token_type": "Bearer",
                                    "scope": PSNClient.permissions.joined(separator: " ")]
        let invalid: [[String: Any]] = [
            ["access_token": ""], ["access_token": "x\0x"], ["access_token": "x\nx"],
            ["token_type": "other"], ["refresh_token": NSNull()], ["refresh_token": ""],
            ["expires_in": 0], ["expires_in": -1], ["expires_in": 61.1]
        ]
        for change in invalid {
            let data = try JSONSerialization.data(withJSONObject: valid.merging(change) { _, new in new })
            let api = PSNExchange(client: client) { _ in (200, data) }
            do { _ = try await api.redeem(request); XCTFail("Invalid grant") }
            catch PSNProblem.invalidReply {}
        }
        // The reference client reads neither the token type nor the scope.
        var minimal = valid
        minimal["token_type"] = nil
        minimal["scope"] = "unchecked"
        let reply = try JSONSerialization.data(withJSONObject: minimal)
        let grant = try await PSNExchange(client: client) { _ in (200, reply) }.redeem(request)
        XCTAssertTrue(grant.valid)
        for (status, body) in [(401, [:]), (400, ["error": "invalid_client"])] as [(Int, [String: String])] {
            let data = try JSONSerialization.data(withJSONObject: body)
            do { _ = try await PSNExchange(client: client) { _ in (status, data) }.redeem(request); XCTFail("Refused") }
            catch PSNProblem.client {}
        }
        for status in [400, 401, 404] {
            do { _ = try await PSNExchange(client: client) { _ in (status, Data()) }.account(for: grant); XCTFail("Expired") }
            catch PSNProblem.accessExpired {}
        }
        for status in [200, 302, 400, 401, 403, 429, 500] {
            let data = status == 200 ? Data(repeating: 0, count: 65537) : try JSONSerialization.data(withJSONObject: valid)
            let api = PSNExchange(client: client) { _ in (status, data) }
            do { _ = try await api.redeem(request); XCTFail("Invalid response") } catch is PSNProblem {}
        }
    }

    func testTransportErrorsNeverIncludePrivateRequestDetails() async throws {
        let client = PSNFixture.client
        let login = try PSNAuthorization(client: client, device: PSNFixture.device)
        let request = try login.exchange(PSNFixture.callback(login.url))
        let api = PSNExchange(client: client) { _ in
            throw NSError(domain: "synthetic", code: 1, userInfo: [NSLocalizedDescriptionKey: "do-not-display"])
        }
        do { _ = try await api.redeem(request); XCTFail("Should fail") }
        catch let problem as PSNProblem {
            guard case .unavailable = problem else { return XCTFail("Expected transport failure") }
            XCTAssertFalse(problem.message.contains("do-not-display"))
        }
    }

    @MainActor
    func testSignInActionOnlyWhenAvailablePairedAndIdle() throws {
        let app = NSApplication.shared
        let oldMenu = app.mainMenu
        defer { app.mainMenu = oldMenu }
        let shell = Shell()
        let session = try XCTUnwrap(app.mainMenu?.item(withTitle: "Session")?.submenu)
        let item = try XCTUnwrap(session.item(withTitle: "Sign In to PSN…"))
        shell.showHome("", paired: true, busy: false, offerSignIn: true)
        XCTAssertFalse(shell.offersSignIn)
        XCTAssertTrue(item.isHidden)
        XCTAssertFalse(shell.validateMenuItem(item))
        let unconfigured = shell.awayOptions()
        XCTAssertEqual(unconfigured.buttons.map(\.title), ["Done", "Home Router…"])
        XCTAssertTrue(unconfigured.informativeText.contains("can’t sign in"))
        var actions = [PSNLinkAction]()
        shell.onPSNSignIn = { _, action in actions.append(action) }
        XCTAssertFalse(item.isHidden)
        XCTAssertEqual(shell.awayOptions().buttons.first?.title, "Sign In to PSN…")
        let form = PSNClientForm()
        XCTAssertNil(form.client)
        XCTAssertFalse(form.fill("CLIENT_ID = \"synthetic-id\""))
        XCTAssertTrue(form.fill("CLIENT_ID = \"synthetic-id\";\nCLIENT_SECRET = \"synthetic-secret\";"))
        XCTAssertEqual(form.client, PSNClient(id: "synthetic-id", secret: "synthetic-secret"))
        shell.showHome("", paired: false, busy: false, offerSignIn: true)
        XCTAssertFalse(shell.offersSignIn)
        XCTAssertFalse(shell.validateMenuItem(item))
        shell.showHome("", paired: true, busy: true, offerSignIn: true)
        XCTAssertFalse(shell.offersSignIn)
        shell.acceptSignInOffer()
        XCTAssertFalse(shell.validateMenuItem(item))
        shell.showHome("", paired: true, busy: false)
        XCTAssertFalse(shell.offersSignIn)
        XCTAssertTrue(shell.validateMenuItem(item))
        shell.showHome("", paired: true, busy: false, offerSignIn: true)
        XCTAssertTrue(shell.offersSignIn)
        XCTAssertTrue(actions.isEmpty)
        shell.acceptSignInOffer()
        shell.acceptSignInOffer()
        XCTAssertFalse(shell.offersSignIn)
        XCTAssertEqual(actions, [.linkAndConnect])
        XCTAssertEqual(actions.first?.title, "Link and Connect")
        XCTAssertTrue(actions.first?.detail.contains("can wake") == true)
        session.performActionForItem(at: session.index(of: item))
        XCTAssertEqual(actions, [.linkAndConnect, .link])
        XCTAssertEqual(actions.last?.title, "Link PS5")
        shell.showVideo(fullscreen: false)
        XCTAssertFalse(shell.offersSignIn)
        XCTAssertFalse(shell.validateMenuItem(item))
        shell.onPSNSignIn = nil
        XCTAssertTrue(item.isHidden)
    }
}
