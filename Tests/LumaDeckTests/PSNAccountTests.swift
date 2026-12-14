import CTransport
import Foundation
import XCTest
@testable import LumaDeck

private final class InMemoryPSNStore: PSNStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var value: Data?
    private var changes = 0
    func read() -> Data? { lock.withLock { value } }
    func replace(_ bytes: Data?) { lock.withLock { value = bytes; changes += 1 } }
    var writes: Int { lock.withLock { changes } }
}

// The transport accepts only the reserved fake URLs. There is no URLSession
// fallback in this test, and no test uses the macOS Keychain.
private actor FakeLogin {
    private let client = PSNFixture.client
    private var refreshValue = UUID().uuidString
    private var accessValue = UUID().uuidString
    private var account: UInt64 = 0x0102030405060708
    private var rotate = true
    private var reject = false
    private var dropProfile = false
    private var afterRenewal: (@Sendable () async throws -> Void)?
    private var profileStatus: [Int] = []
    private(set) var exchanges = 0, renewals = 0, profiles = 0

    func changeAccount() { account += 1 }
    func noRotation() { rotate = false }
    func invalidate() { reject = true }
    func interruptProfile() { dropProfile = true }
    func refuseProfiles(_ status: [Int]) { profileStatus = status }
    func onNextRenewal(_ hook: @escaping @Sendable () async throws -> Void) { afterRenewal = hook }

    func send(_ request: URLRequest) async throws -> (Int, Data) {
        func json(_ object: [String: Any], _ status: Int = 200) throws -> (Int, Data) {
            (status, try JSONSerialization.data(withJSONObject: object))
        }
        guard request.value(forHTTPHeaderField: "Authorization") == PSNFixture.basic else { throw PSNProblem.invalidReply }
        if request.url?.absoluteString.hasPrefix(client.token.absoluteString + "/") == true {
            profiles += 1
            if dropProfile {
                dropProfile = false
                throw URLError(.timedOut)
            }
            guard request.httpMethod == "GET", request.url == client.identity(accessValue).url
            else { throw PSNProblem.invalidReply }
            if !profileStatus.isEmpty { return (profileStatus.removeFirst(), Data()) }
            return try json(["user_id": String(account)])
        }
        guard request.url == client.token, request.httpMethod == "POST" else { throw PSNProblem.invalidReply }
        let body = PSNFixture.fields(request)
        guard body["client_id"] == nil, body["client_secret"] == nil, body["redirect_uri"] == PSNClient.redirect,
              body["scope"] == PSNClient.permissions.joined(separator: " ") else { throw PSNProblem.invalidReply }
        switch body["grant_type"] {
        case "authorization_code":
            guard body["code"] == "one+time/&=" else { throw PSNProblem.invalidReply }
            exchanges += 1
        case "refresh_token":
            guard body["refresh_token"] == refreshValue, body["code"] == nil else { throw PSNProblem.invalidReply }
            renewals += 1
            if reject { return try json(["error": "invalid_grant"], 400) }
            if rotate { refreshValue = UUID().uuidString }
        default: throw PSNProblem.invalidReply
        }
        accessValue = UUID().uuidString
        var fields: [String: Any] = ["access_token": accessValue, "token_type": "Bearer", "expires_in": 3600,
                                     "scope": PSNClient.permissions.joined(separator: " ")]
        if rotate || body["grant_type"] == "authorization_code" { fields["refresh_token"] = refreshValue }
        let response = try json(fields)
        if body["grant_type"] == "refresh_token", let hook = afterRenewal {
            afterRenewal = nil
            try await hook()
        }
        return response
    }
}

final class PSNAccountTests: XCTestCase {
    private let local = Registration(host: [10, 0, 0, 42].map(String.init).joined(separator: "."), mac: Data(repeating: 1, count: 6),
                                     registrationKey: Data(repeating: 2, count: 16), sessionKey: Data(repeating: 3, count: 16))
    private let store = InMemoryPSNStore()
    private let endpoint = FakeLogin()

    private func service() -> PSNAccount {
        PSNAccount(client: PSNFixture.client, send: { [endpoint] in try await endpoint.send($0) }, store: store) { _ in
            [PSNDevice(uid: Data(repeating: 1, count: 32), name: "One"),
             PSNDevice(uid: Data(repeating: 2, count: 32), name: "Two")]
        }
    }

    private func link(_ service: PSNAccount) async throws {
        try await service.link(local, present: { PSNFixture.callback($0) }) { names in
            XCTAssertTrue(names == ["One", "Two"])
            return 1
        }
    }

    func testOneTimeLinkRelaunchAndRotatingRenewal() async throws {
        let first = service()
        let initial = try await first.access(for: local)
        XCTAssertTrue(initial == nil)
        try await link(first)
        XCTAssertEqual(store.writes, 1)
        let reopened = service()
        let ticket = try await reopened.access(for: local)
        let old = try XCTUnwrap(ticket)
        XCTAssertTrue(old.uid == Data(repeating: 2, count: 32))
        XCTAssertTrue(old.account == Data([8,7,6,5,4,3,2,1]) && old.boundAccount == old.account)
        XCTAssertFalse(String(reflecting: old).contains(old.access))
        _ = try await reopened.access(for: local, now: old.expires.addingTimeInterval(-61))
        XCTAssertEqual(store.writes, 1)
        let fresh = try await reopened.access(for: local, now: old.expires.addingTimeInterval(-60))
        XCTAssertTrue(fresh != nil && fresh?.access != old.access)
        _ = try await reopened.access(for: local, now: old.expires.addingTimeInterval(3600))
        let exchanges = await endpoint.exchanges, renewals = await endpoint.renewals
        XCTAssertEqual(exchanges, 1)
        XCTAssertEqual(renewals, 2)
        XCTAssertEqual(store.writes, 3)
        try await reopened.remove()
        XCTAssertNil(store.read())
        let afterRemoval = try await first.access(for: local)
        XCTAssertTrue(afterRemoval == nil)
    }

    func testLinkFromASignInWithoutADeviceIdentifierNeedsANewSignIn() async throws {
        let service = service()
        try await link(service)
        let saved = try XCTUnwrap(store.read())
        var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: saved) as? [String: Any])
        XCTAssertEqual(fields["deviceSignIn"] as? Bool, true)
        // A link saved by a build whose sign-in address had no identifier.
        fields["deviceSignIn"] = nil
        try store.replace(JSONSerialization.data(withJSONObject: fields))
        do {
            _ = try await service.access(for: local)
            XCTFail("An unbound grant was offered for PSN play")
        } catch PSNProblem.signInAgain {}
        let renewals = await endpoint.renewals
        XCTAssertEqual(renewals, 0)
        try await link(service)
        let ticket = try await service.access(for: local)
        XCTAssertNotNil(ticket)
    }

    func testRenewalWithoutReplacementKeepsExistingRefreshGrant() async throws {
        await endpoint.noRotation()
        let service = service()
        try await link(service)
        for offset in [3600.0, 7200.0] {
            let ticket = try await service.access(for: local, now: Date().addingTimeInterval(offset))
            XCTAssertTrue(ticket != nil)
        }
        let renewals = await endpoint.renewals
        XCTAssertEqual(renewals, 2)
    }

    func testRotationSurvivesProfileOutageAndRelaunchWithoutSkippingVerification() async throws {
        let initial = service()
        try await link(initial)
        await endpoint.interruptProfile()
        let now = Date().addingTimeInterval(3600)
        do {
            _ = try await initial.access(for: local, now: now)
            XCTFail("A pending grant needs a successful profile check")
        } catch PSNProblem.unavailable {}
        XCTAssertEqual(store.writes, 2)
        let reopened = service()
        let recovered = try await reopened.access(for: local, now: now.addingTimeInterval(30))
        XCTAssertTrue(recovered != nil)
        let renewals = await endpoint.renewals, profiles = await endpoint.profiles
        XCTAssertEqual(renewals, 1)
        XCTAssertEqual(profiles, 3)
        _ = try await reopened.access(for: local, now: now.addingTimeInterval(3600))
        let next = await endpoint.renewals
        XCTAssertEqual(next, 2)
    }

    func testEarlyExpiryRecoversOnceWithoutRetryingDeniedPermissions() async throws {
        let account = service()
        try await link(account)
        await endpoint.refuseProfiles([401])
        let recovered = try await account.access(for: local)
        XCTAssertTrue(recovered != nil)
        let first = await endpoint.renewals
        XCTAssertEqual(first, 1)
        await endpoint.refuseProfiles([401, 401])
        do {
            _ = try await account.access(for: local)
            XCTFail("Repeated refusal should stop after one renewal")
        } catch PSNProblem.accessExpired {}
        await endpoint.refuseProfiles([403])
        do {
            _ = try await account.access(for: local)
            XCTFail("Permission failure should require a new sign-in")
        } catch PSNProblem.signInAgain {}
        let total = await endpoint.renewals
        XCTAssertEqual(total, 2)
    }

    func testFailedRenewalNeverSavesOrFallsBackToExpiredGrant() async throws {
        let service = service()
        try await link(service)
        await endpoint.invalidate()
        do {
            _ = try await service.access(for: local, now: Date().addingTimeInterval(3600))
            XCTFail("Expired access should require interactive sign-in")
        } catch PSNProblem.signInAgain {}
        XCTAssertEqual(store.writes, 1)
    }

    func testCompletedRotationSurvivesConnectionCancellationWithoutAnotherRequest() async throws {
        let account = service()
        try await link(account)
        await endpoint.onNextRenewal { withUnsafeCurrentTask { $0?.cancel() } }
        let task = Task { [local] in
            try await account.access(for: local, now: Date().addingTimeInterval(3600))
        }
        do {
            _ = try await task.value
            XCTFail("Cancelled access must not begin a session")
        } catch is CancellationError {}
        let profiles = await endpoint.profiles
        XCTAssertEqual(profiles, 1)
        XCTAssertEqual(store.writes, 2)
        // A fresh actor must be able to renew the saved replacement. The
        // simulated server no longer accepts the previous refresh grant.
        let resumed = try await service().access(for: local, now: Date().addingTimeInterval(7200))
        XCTAssertTrue(resumed != nil)
    }

    func testCompletedRotationDoesNotRestoreRemovedLink() async throws {
        let account = service()
        try await link(account)
        await endpoint.onNextRenewal { try await account.remove() }
        do {
            _ = try await account.access(for: local, now: Date().addingTimeInterval(3600))
            XCTFail("Superseded renewal must not hand off access")
        } catch is CancellationError {}
        XCTAssertEqual(store.writes, 2)
        XCTAssertNil(store.read())
    }

    func testChangedConsoleAndAccountFailBeforeUse() async throws {
        let service = service()
        try await link(service)
        for replaceConsole in [true, false] {
            let changed = Registration(host: local.host,
                                       mac: replaceConsole ? Data(repeating: 4, count: 6) : local.mac,
                                       registrationKey: local.registrationKey,
                                       sessionKey: replaceConsole ? local.sessionKey : Data(repeating: 5, count: 16))
            do {
                _ = try await service.access(for: changed)
                XCTFail("Unexpected access after pairing change")
            } catch PSNProblem.wrongConsole {}
        }
        let profiles = await endpoint.profiles
        XCTAssertEqual(profiles, 1)
        await endpoint.changeAccount()
        do {
            _ = try await service.access(for: local, now: Date().addingTimeInterval(3600))
            XCTFail("Unexpected access after account change")
        } catch PSNProblem.signInAgain {}
        XCTAssertEqual(store.writes, 2)
        do {
            _ = try await self.service().access(for: local)
            XCTFail("A replacement grant cannot change the bound account")
        } catch PSNProblem.signInAgain {}
    }

    func testFailedSignInAndCancelledSelectionKeepPreviousRecord() async throws {
        let service = service()
        try await link(service)
        let before = store.read()
        do {
            try await service.link(local, present: { _ in throw PSNProblem.cancelled },
                                   select: { _ in XCTFail("Selection before login"); return 0 })
            XCTFail("Unexpected acceptance")
        } catch PSNProblem.cancelled {}
        do {
            try await service.link(local, present: { PSNFixture.callback($0) }, select: { _ in -1 })
            XCTFail("Selection must be explicit")
        } catch PSNProblem.cancelled {}
        XCTAssertTrue(store.read() == before)
        XCTAssertEqual(store.writes, 1)
    }

    func testRemovedAccountRejectsLateSelection() async throws {
        let service = service()
        do {
            try await service.link(local, present: { PSNFixture.callback($0) }, select: { _ in
                try await service.remove()
                return 0
            })
            XCTFail("A superseded selection must not restore a removed account")
        } catch is CancellationError {}
        XCTAssertNil(store.read())
        XCTAssertEqual(store.writes, 1)
    }

    func testCancelledBrowserCannotReachExchange() async throws {
        let service = service()
        let task = Task { [local] in
            try await service.link(local, present: { url in
                withUnsafeCurrentTask { $0?.cancel() }
                return PSNFixture.callback(url)
            }, select: { _ in XCTFail("No selection after cancellation"); return 0 })
        }
        do { try await task.value; XCTFail("Cancelled sign-in must stop") } catch is CancellationError {}
        let count = await endpoint.exchanges
        XCTAssertEqual(count, 0)
        XCTAssertEqual(store.writes, 0)
    }

    func testDeviceListRequiresOneClearChoiceForEveryLabel() throws {
        func make(_ n: UInt8, _ label: String) -> PSNDevice { .init(uid: Data(repeating: n, count: 32), name: label) }
        let one = make(1, "Home")
        XCTAssertEqual(try PSNDevice.validate([one]).count, 1)
        let wide = String(repeating: "🎮", count: 32)
        XCTAssertEqual(try PSNDevice.validate([one, make(2, wide)]).last?.name, wide)
        XCTAssertThrowsError(try PSNDevice.validate([make(1, wide + "A")]))
        for list in [[], [one, make(1, "Other")], [one, make(2, " home ")],
                     [make(0, "Home")], [make(2, "\n")], [make(2, "Home\u{202e}One")],
                     [PSNDevice(uid: Data([1]), name: "Home")]] {
            XCTAssertThrowsError(try PSNDevice.validate(list))
        }
    }

    func testRealDeviceIDGeneratorAndWakeGateWithoutAnyContact() throws {
        let one = try PSNAccount.deviceID(), two = try PSNAccount.deviceID()
        XCTAssertTrue(one.utf8.count == 48 && two.utf8.count == 48 && one != two)
        for state: Int32 in [-1, 0, 1, 2] {
            for bits in 0..<8 {
                let result = PSNConnection.eligible(state: state, allowWake: bits & 1 != 0,
                                                    sentWake: bits & 2 != 0, validation: bits & 4 != 0)
                XCTAssertEqual(result, state == 0 && bits == 1)
            }
        }
        let request = StreamRequest(path: .psn, metered: true, retryLimit: 20_000)
        XCTAssertEqual(request.kbps, 12_000)
        XCTAssertEqual(StreamRequest(path: .psn, metered: false, retryLimit: 20_000).kbps, 20_000)
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any])
        XCTAssertEqual(Set(fields.keys), ["path", "kbps"])
        XCTAssertEqual(fields["path"] as? String, "psn")
    }

    func testInvalidProfileResponsesAreRejectedBeforePresentation() async throws {
        let grant = PSNGrant(access: UUID().uuidString, refresh: UUID().uuidString, expires: .distantFuture)
        for value in ["0", "-1", " +9", "18446744073709551616", "n/a"] {
            let api = PSNExchange(client: PSNFixture.client) { _ in
                (200, try JSONSerialization.data(withJSONObject: ["user_id": value]))
            }
            do { _ = try await api.account(for: grant); XCTFail("Unexpected account") }
            catch PSNProblem.invalidReply {}
        }
    }

    func testLinkThenLocalReplyDuringSetupUsesOriginalProbeAndNeverRequestsConsole() async throws {
        let account = service()
        try await link(account)
        let result = try await account.access(for: local)
        let ticket = try XCTUnwrap(result)
        for reply: Int32 in [-1, 1, 2] {
            var released = 0
            let connection = PSNConnection(driver: .init(prepare: { access, current, rate, _, _ in
                XCTAssertTrue(access.uid == Data(repeating: 2, count: 32))
                XCTAssertTrue(access.mac == current && rate == 20000)
                return OpaquePointer(bitPattern: 1)
            }, start: { _, context, check, sent in
                XCTAssertTrue(check(context, false))
                XCTAssertFalse(check(context, true))
                XCTAssertFalse(sent)
                return false
            }, cancel: { _ in XCTFail("No stop requested") }, discard: { _ in released += 1; return false }))
            let outcome = connection.start(ticket, for: local, kbps: 20000, callbacks: LDCallbacks(),
                                           recheck: { var route = LDRoute(); route.index = 12; return (reply, route) },
                                           requesting: { XCTFail("Local reply must prevent the PSN request") })
            guard case let .local(state, route) = outcome else { return XCTFail("Local probe was dropped") }
            XCTAssertEqual(state, reply)
            XCTAssertEqual(route.index, 12)
            XCTAssertEqual(released, 1)
        }
    }

    func testAwakeCapableRequestIsNeverRetriedEvenOnTimeout() async throws {
        let account = service()
        try await link(account)
        let result = try await account.access(for: local)
        let ticket = try XCTUnwrap(result)
        for success in [true, false] {
            var requests = 0, releases = 0, preparations = 0
            let connection = PSNConnection(driver: .init(prepare: { _, _, _, _, _ in
                preparations += 1
                return OpaquePointer(bitPattern: 1)
            }, start: { _, context, check, sent in
                guard check(context, false), check(context, true) else { return false }
                sent = true
                return success
            }, cancel: { _ in XCTFail("No cancellation") }, discard: { _ in releases += 1; return false }))
            func start() -> PSNConnection.Outcome {
                connection.start(ticket, for: local, kbps: 12000, callbacks: LDCallbacks(),
                                 recheck: { (0, LDRoute()) }, requesting: { requests += 1 })
            }
            switch start() {
            case .started where success: break
            case .failed(requested: true) where !success: break
            default: XCTFail("Lost ownership or request evidence")
            }
            guard case .cancelled = start() else { return XCTFail("Second start should be blocked") }
            XCTAssertEqual(requests, 1)
            XCTAssertEqual(preparations, 1)
            XCTAssertEqual(releases, success ? 0 : 1)
        }
    }

    func testNativeSetupRetiresBeforeStopCompletes() async throws {
        let account = service()
        try await link(account)
        let result = try await account.access(for: local)
        let ticket = try XCTUnwrap(result)
        let queue = DispatchQueue(label: "Synthetic PSN setup")
        let entered = expectation(description: "Preparing")
        let finished = expectation(description: "Stopped")
        let wait = DispatchSemaphore(value: 0)
        let retired = DispatchSemaphore(value: 0)
        let connection = PSNConnection(driver: .init(prepare: { _, _, _, _, _ in OpaquePointer(bitPattern: 1) },
            start: { _, context, check, _ in
                XCTAssertTrue(check(context, false))
                entered.fulfill()
                XCTAssertEqual(wait.wait(timeout: .now() + 3), .success)
                XCTAssertFalse(check(context, true))
                return false
            }, cancel: { _ in wait.signal() }, discard: { _ in retired.signal(); return false }))
        queue.async { [local] in
            let outcome = connection.start(ticket, for: local, kbps: 12000, callbacks: LDCallbacks(),
                                           recheck: { (0, LDRoute()) }, requesting: { XCTFail("Unexpected request") })
            guard case .cancelled = outcome else { return XCTFail("Stop should supersede start") }
        }
        await fulfillment(of: [entered], timeout: 2)
        connection.cancel(on: queue) {
            XCTAssertEqual(retired.wait(timeout: .now()), .success)
            finished.fulfill()
        }
        await fulfillment(of: [finished], timeout: 2)
    }

    func testLookupOneShotAndLateResultAfterCancellation() async throws {
        let account = service()
        try await link(account)
        let queue = DispatchQueue(label: "Suspended delivery")
        queue.suspend()
        let connection = PSNConnection()
        let stopped = expectation(description: "Lookup retired")
        XCTAssertTrue(connection.resolve(account, for: local, on: queue) { _ in XCTFail("Late result") })
        XCTAssertFalse(connection.resolve(account, for: local, on: queue) { _ in XCTFail("Duplicate result") })
        connection.cancel(on: queue) { stopped.fulfill() }
        queue.resume()
        await fulfillment(of: [stopped], timeout: 2)
        XCTAssertFalse(connection.resolve(account, for: local, on: queue) { _ in XCTFail("Stale lookup") })
    }

    func testCancellationDuringDeviceLookupBeforeHandleExists() async throws {
        let account = service()
        try await link(account)
        let result = try await account.access(for: local)
        let ticket = try XCTUnwrap(result)
        let queue = DispatchQueue(label: "Synthetic device preflight")
        let entered = expectation(description: "Query entered")
        let finished = expectation(description: "Lookup retired")
        let advance = DispatchSemaphore(value: 0)
        let connection = PSNConnection(driver: .init(prepare: { _, _, _, _, lookup in
            XCTAssertFalse(lookup.cancelled(lookup.context))
            entered.fulfill()
            XCTAssertEqual(advance.wait(timeout: .now() + 2), .success)
            XCTAssertTrue(lookup.cancelled(lookup.context))
            return nil
        }, start: { _, _, _, _ in XCTFail("No session expected"); return false },
           cancel: { _ in XCTFail("Handle was never published") },
           discard: { _ in XCTFail("No handle to release"); return false }))
        queue.async { [local] in
            let outcome = connection.start(ticket, for: local, kbps: 12000, callbacks: LDCallbacks(),
                                           recheck: { (0, LDRoute()) }, requesting: { XCTFail("Unexpected request") })
            guard case .cancelled = outcome else { return XCTFail("Lookup didn't observe stop") }
        }
        await fulfillment(of: [entered], timeout: 2)
        connection.cancel(on: queue) { finished.fulfill() }
        advance.signal()
        await fulfillment(of: [finished], timeout: 2)
    }

    func testCancelDuringSignInDeviceListCannotReachPickerOrSave() async throws {
        let entered = expectation(description: "Device list in progress")
        let release = DispatchSemaphore(value: 0)
        let account = PSNAccount(client: PSNFixture.client, send: { [endpoint] in try await endpoint.send($0) },
                                 store: store) { _ in
            try await PSNDeviceQuery.run { lookup in
                XCTAssertFalse(lookup.cancelled(lookup.context))
                entered.fulfill()
                XCTAssertEqual(release.wait(timeout: .now() + 2), .success)
                XCTAssertTrue(lookup.cancelled(lookup.context))
                return [PSNDevice(uid: Data(repeating: 1, count: 32), name: "One")]
            }
        }
        let task = Task { [local] in
            try await account.link(local, present: { PSNFixture.callback($0) }) { _ in
                XCTFail("Late device list reached the picker")
                return 0
            }
        }
        await fulfillment(of: [entered], timeout: 2)
        task.cancel()
        release.signal()
        do { try await task.value; XCTFail("Cancelled list was accepted") } catch is CancellationError {}
        XCTAssertEqual(store.writes, 0)
    }

    func testConfirmedMismatchRetiresOnlyTheExactLinkAfterJoin() async throws {
        for mismatchAtDiscard in [false, true] {
            let account = service()
            try await link(account)
            let result = try await account.access(for: local)
            let ticket = try XCTUnwrap(result)
            let connection = PSNConnection(driver: .init(prepare: { _, _, _, _, _ in OpaquePointer(bitPattern: 1) },
                start: { _, context, check, requested in
                    requested = check(context, false) && check(context, true)
                    return !mismatchAtDiscard
                }, cancel: { _ in XCTFail("Unexpected interrupt") }, discard: { _ in mismatchAtDiscard }))
            _ = connection.start(ticket, for: local, kbps: 12000, callbacks: LDCallbacks(),
                                 recheck: { (0, LDRoute()) }, requesting: {})
            let finished = expectation(description: "Link retirement")
            connection.joined(mismatch: !mismatchAtDiscard, account: account) { finished.fulfill() }
            await fulfillment(of: [finished], timeout: 2)
            let afterJoin = service()
            let before = await endpoint.profiles
            do {
                _ = try await afterJoin.access(for: local)
                XCTFail("A rejected console should stay disabled across launch")
            } catch PSNProblem.wrongConsole {}
            let after = await endpoint.profiles
            XCTAssertEqual(after, before)
            try await link(afterJoin)
            try await afterJoin.reject(ticket.link)
            let replacement = try await afterJoin.access(for: local)
            XCTAssertTrue(replacement != nil && replacement?.link != ticket.link)
        }
    }

    func testRouterFailureKeepsPSNSignInGuidanceAndStopsWakeDisabledRetries() {
        for retry in [true, false] {
            let fallback = "No router reply."
            let message = PSNProblem.signInAgain.message
            let mixed = SearchStep.failure(psn: .signInAgain, fallback: fallback, retry: retry)
            XCTAssertEqual(mixed.message, message)
            XCTAssertFalse(mixed.retry)
            let temporary = SearchStep.failure(psn: .unavailable, fallback: fallback, retry: retry)
            XCTAssertEqual(temporary.message, PSNProblem.unavailable.message)
            XCTAssertEqual(temporary.retry, retry)
            // Retries never use PSN. A refused setup waits for the next Connect.
            let refused = SearchStep.failure(psn: .setupFailed, fallback: fallback, retry: retry)
            XCTAssertEqual(refused.message, PSNProblem.setupFailed.message)
            XCTAssertFalse(refused.retry)
            let single = SearchStep.failure(psn: nil, fallback: fallback, retry: retry)
            XCTAssertEqual(single.message, fallback)
            XCTAssertEqual(single.retry, retry)
        }
    }

    func testSignInOfferNeedsARoutedMissDuringAnExplicitConnection() {
        var route = LDRoute()
        func eligible(_ state: Int32 = 0, wake: Bool = true, sent: Bool = false, validation: Bool = false) -> Bool {
            Attempt.SignIn.eligible(route: route, state: state, allowWake: wake, sentWake: sent, validation: validation)
        }
        XCTAssertFalse(eligible())
        route.index = 2
        XCTAssertTrue(eligible())
        XCTAssertFalse(eligible(1))
        XCTAssertFalse(eligible(2))
        XCTAssertFalse(eligible(-1))
        XCTAssertFalse(eligible(wake: false))
        XCTAssertFalse(eligible(sent: true))
        XCTAssertFalse(eligible(validation: true))
        // Another network can reuse the home address range or use a VPN.
        route.direct = true
        XCTAssertTrue(eligible())
        route.tunnel = true
        XCTAssertTrue(eligible())
        route.away = 1
        XCTAssertFalse(eligible())
        route.direct = true
        XCTAssertFalse(eligible())
        route.direct = false
        route.tunnel = true
        XCTAssertFalse(eligible())
        route.tunnel = false
        route.away = 1
        XCTAssertFalse(eligible())
    }

    func testConnectFromSavedLinkThroughRouteChoiceAndJoinedStop() async throws {
        // The real Attempt queue, actor, cancellation guard and notices run
        // together. Nothing below uses the actual network or creates a session.
        enum Case: CaseIterable {
            case direct, psn, lateLocal, lateMismatch, requestTimeout, unlinked, denied, recovery, validation
            case firstUse, renewalNeeded, interrupted, recoveryAtHome, slowHome, overlappingWiFi
            case firstUseOnHomeRange
        }
        final class Trace: @unchecked Sendable {
            // Read only on the transport queue until stop is acknowledged.
            var request: StreamRequest?
            var probes = 0, router = 0, prepares = 0, requests = 0, retirements = 0
            var connected = false
            var retry: Bool?
            var offer: Attempt.SignIn?
            var callback = LDCallbacks()
        }
        for example in Case.allCases {
            let account = service()
            try await link(account)
            if [.unlinked, .firstUse, .firstUseOnHomeRange].contains(example) { try await account.remove() }
            if example == .denied || example == .renewalNeeded { await endpoint.refuseProfiles([403]) }
            if example == .interrupted { await endpoint.interruptProfile() }
            let profiles = await endpoint.profiles
            let trace = Trace()
            let terminal = expectation(description: "Connected or refused")
            let retired = expectation(description: "Joined attempt")
            let network = Attempt.Network(locate: { _ in
                var route = LDRoute()
                route.index = 2
                route.direct = [.direct, .slowHome, .overlappingWiFi, .recoveryAtHome, .firstUseOnHomeRange].contains(example) ||
                    trace.probes > 0 && example == .lateLocal
                return route
            }, probe: { _, route in
                trace.probes += 1
                if example == .slowHome { return trace.probes >= 4 ? 1 : 0 }
                if example == .overlappingWiFi || example == .firstUseOnHomeRange { return 0 }
                if route.away != 0 || route.direct { return 1 }
                if trace.probes == 2 && example == .lateMismatch { return -1 }
                return 0
            }, router: { _, cancelled in
                XCTAssertFalse(cancelled())
                trace.router += 1
                guard example == .unlinked || example == .denied else { return nil }
                var route = LDRoute()
                route.away = 1
                return route
            }, close: { _ in }, wake: { _, _ in
                XCTFail("No standby console in these scenarios")
                return false
            }, start: { _, _, _, callbacks in
                callbacks.event(callbacks.context, 1)
                return OpaquePointer(bitPattern: 1)
            }, stop: { _, rest in
                XCTAssertFalse(rest)
                trace.retirements += 1
                return false
            })
            let psn = PSNConnection(driver: .init(prepare: { _, _, _, callbacks, lookup in
                XCTAssertFalse(lookup.cancelled(lookup.context))
                if example == .overlappingWiFi { XCTAssertEqual(trace.probes, 7) }
                trace.prepares += 1
                trace.callback = callbacks
                return OpaquePointer(bitPattern: 2)
            }, start: { _, context, check, requested in
                guard check(context, false), check(context, true) else { return false }
                requested = true
                trace.requests += 1
                if example == .requestTimeout { return false }
                trace.callback.event(trace.callback.context, 1)
                return true
            }, cancel: { _ in }, discard: { _ in
                trace.retirements += 1
                return false
            }))
            let decoder = VideoDecoder(generation: 1, measure: { _, _, _, _ in }, output: { _ in }, failure: { _ in })
            let attempt = Attempt(id: 1, health: MediaHealth(), decoder: decoder, validation: example == .validation,
                                  psnAccount: account, network: network, psn: psn) { notice in
                switch notice {
                case .request(let request):
                    XCTAssertNil(trace.request)
                    trace.request = request
                case .online: trace.connected = true; terminal.fulfill()
                case .lost(_, let retry, let offer):
                    trace.retry = retry
                    trace.offer = offer
                    terminal.fulfill()
                case .tryingAway: break
                default: XCTFail("Unexpected attempt event")
                }
            }
            attempt.start(local, allowWake: ![.recovery, .validation, .recoveryAtHome].contains(example),
                          metered: { true }, retryLimit: 20000)
            await fulfillment(of: [terminal], timeout: 7)
            attempt.stop(rest: false) { retired.fulfill() }
            await fulfillment(of: [retired], timeout: 2)
            let checked = await endpoint.profiles
            let usePSN = [.psn, .requestTimeout, .overlappingWiFi].contains(example)
            let preparePSN = usePSN || example == .lateLocal || example == .lateMismatch
            let useRouter = example == .unlinked || example == .denied
            let direct = [.direct, .lateLocal, .slowHome, .recoveryAtHome].contains(example)
            let success = example == .psn || example == .overlappingWiFi || direct || useRouter
            let missed = [.firstUse, .renewalNeeded, .interrupted, .firstUseOnHomeRange].contains(example)
            let refused = [.denied, .renewalNeeded, .interrupted].contains(example)
            XCTAssertEqual(checked - profiles, preparePSN || refused ? 1 : 0)
            XCTAssertEqual(trace.prepares, preparePSN ? 1 : 0)
            XCTAssertEqual(trace.requests, usePSN ? 1 : 0)
            XCTAssertEqual(trace.router, useRouter || missed || example == .recovery ? 1 : 0)
            XCTAssertEqual(trace.offer, example == .firstUse || example == .firstUseOnHomeRange ? .firstUse :
                           example == .renewalNeeded ? .renew : nil)
            if missed { XCTAssertGreaterThanOrEqual(trace.probes, 7) }
            if example == .interrupted { XCTAssertEqual(trace.retry, true) }
            XCTAssertEqual(trace.connected, success)
            XCTAssertEqual(trace.retirements, (preparePSN ? 1 : 0) + (direct || useRouter ? 1 : 0))
            XCTAssertEqual(trace.request?.path, direct ? .local : useRouter ? .wireGuard : usePSN ? .psn : nil)
            XCTAssertEqual(trace.request?.kbps, direct ? 40000 : useRouter || usePSN ? 12000 : nil)
            if example == .lateMismatch || example == .requestTimeout { XCTAssertEqual(trace.retry, false) }
        }
    }

    func testHomeConsoleBehindASystemVPNRouteUsesThePhysicalInterface() async {
        // A VPN can hold a host route for the console's home address, so the
        // system route is a tunnel even on the home network. Only a matching
        // console on the physical interface selects it.
        enum Case: CaseIterable { case home, awayOnSameRange, anotherConsoleOnLink }
        final class Trace: @unchecked Sendable {
            // Read only on the transport queue until stop is acknowledged.
            var probed: [UInt32] = []
            var started: LDRoute?
            var request: StreamRequest?
        }
        for example in Case.allCases {
            let trace = Trace()
            let terminal = expectation(description: "Connected")
            let retired = expectation(description: "Joined attempt")
            let network = Attempt.Network(locate: { _ in
                var route = LDRoute()
                route.index = 9
                route.tunnel = true
                return route
            }, probe: { _, route in
                trace.probed.append(route.index)
                guard route.index == 5 else { return 1 }
                return example == .home ? 1 : example == .anotherConsoleOnLink ? -1 : 0
            }, router: { _, _ in
                XCTFail("No router in these scenarios")
                return nil
            }, close: { _ in }, wake: { _, _ in
                XCTFail("No standby console in these scenarios")
                return false
            }, start: { _, route, _, callbacks in
                trace.started = route
                callbacks.event(callbacks.context, 1)
                return OpaquePointer(bitPattern: 1)
            }, stop: { _, _ in false }, link: { _ in
                var route = LDRoute()
                route.index = 5
                route.direct = true
                return route
            })
            let decoder = VideoDecoder(generation: 1, measure: { _, _, _, _ in }, output: { _ in }, failure: { _ in })
            let attempt = Attempt(id: 1, health: MediaHealth(), decoder: decoder, network: network) { notice in
                switch notice {
                case .request(let request): trace.request = request
                case .online: terminal.fulfill()
                default: XCTFail("Unexpected attempt event")
                }
            }
            attempt.start(local, allowWake: true, metered: { false }, retryLimit: 20000)
            await fulfillment(of: [terminal], timeout: 7)
            attempt.stop(rest: false) { retired.fulfill() }
            await fulfillment(of: [retired], timeout: 2)
            XCTAssertEqual(trace.probed, example == .home ? [5] : [5, 9])
            XCTAssertEqual(trace.started?.index, example == .home ? 5 : 9)
            XCTAssertEqual(trace.request?.path, example == .home ? .local : .tunnel)
            XCTAssertEqual(trace.request?.kbps, example == .home ? 40000 : 20000)
        }
    }

    func testCheckOutputMasksCredentialsIdentifiersAndAddresses() {
        let grant = "0f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0"
        let line = "Bearer \(grant) at 192.168.1.20 via 44-234-1-2-pushcl for aa:bb:cc:dd:ee:ff " +
            "id 0123456789abcdef0123456789abcdef key QWxhZGRpbjpvcGVuIHNlc2FtZTEyMw==\u{7}"
        let text = PSNCheck.masked(line, hiding: [grant])
        for secret in [grant, "192.168.1.20", "44-234-1-2", "aa:bb:cc:dd:ee:ff", "0123456789abcdef",
                       "QWxhZGRpbjpvcGVu", "\u{7}"] {
            XCTAssertFalse(text.contains(secret), secret)
        }
        XCTAssertTrue(text.contains("Bearer <grant>"))
        let plain = "websocket_thread_func: chiaki_holepunch_session_create stopped with code 6"
        XCTAssertEqual(PSNCheck.masked(plain), plain)
        XCTAssertLessThanOrEqual(PSNCheck.masked(String(repeating: "a ", count: 900)).count, 400)
    }
}
