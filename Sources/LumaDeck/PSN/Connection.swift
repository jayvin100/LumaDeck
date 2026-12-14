import CTransport
import Foundation

extension PSNAccount {
    /// The live service. Client values come only from what the owner entered
    /// in the app. Neither a local PS5 pairing nor an imported peer supplies them.
    static func provisioned() -> PSNAccount {
        PSNAccount(client: nil, send: { try await PSNHTTP.send($0) }, store: PSNKeychain(),
                   clients: PSNKeychain(account: "client"), enumerate: { access in
            try await PSNDeviceQuery.run { try devices(access, lookup: $0) }
        })
    }

    static func deviceID() throws -> String {
        var bytes = [CChar](repeating: 0, count: 256)
        let count = bytes.count
        guard ld_psn_device_id(&bytes, count) else { throw PSNProblem.configuration }
        return String(cString: bytes)
    }

    private final class List {
        var values = [PSNDevice]()
        var invalid = false
    }

    private static func devices(_ access: String, lookup: LDPSNLookup) throws -> [PSNDevice] {
        guard !access.isEmpty, !access.utf8.contains(0) else { throw PSNProblem.invalidReply }
        let output = List()
        let ok = ld_psn_devices(access, Unmanaged.passUnretained(output).toOpaque(), { context, uid, name in
            let list = Unmanaged<List>.fromOpaque(context!).takeUnretainedValue()
            guard let uid, let name, let label = String(validatingCString: name) else {
                list.invalid = true
                return
            }
            list.values.append(PSNDevice(uid: Data(bytes: uid, count: 32), name: label))
        }, lookup)
        guard ok else { throw PSNProblem.unavailable }
        guard !output.invalid else { throw PSNProblem.invalidReply }
        return output.values
    }
}

/// A blocking libchiaki list operation runs off the account actor. The caller
/// retains the cancellation flag until the last synchronous C callback returns.
final class PSNDeviceQuery: @unchecked Sendable {
    private static let queue = DispatchQueue(label: "LumaDeck.PSN.devices", qos: .userInitiated)
    private let lock = NSLock()
    private var stopped = false
    private var cancelled: Bool { lock.withLock { stopped } }

    static func run(_ fetch: @escaping @Sendable (LDPSNLookup) throws -> [PSNDevice]) async throws -> [PSNDevice] {
        try Task.checkCancellation()
        let query = PSNDeviceQuery()
        return try await withTaskCancellationHandler {
            let result: Result<[PSNDevice], Error> = await withCheckedContinuation { continuation in
                queue.async {
                    let result = Result {
                        guard !query.cancelled else { throw CancellationError() }
                        let lookup = LDPSNLookup(context: Unmanaged.passUnretained(query).toOpaque(), cancelled: { context in
                            Unmanaged<PSNDeviceQuery>.fromOpaque(context!).takeUnretainedValue().cancelled
                        })
                        return try withExtendedLifetime(query) { try fetch(lookup) }
                    }
                    continuation.resume(returning: result)
                }
            }
            try Task.checkCancellation()
            return try result.get()
        } onCancel: {
            query.lock.withLock { query.stopped = true }
        }
    }
}

/// Per connection attempt. An OAuth lookup can be cancelled independently of
/// libchiaki. Only publish an initialized handle while the setup call owns it.
final class PSNConnection: @unchecked Sendable {
    struct Driver {
        let prepare: (PSNAccess, Data, UInt32, LDCallbacks, LDPSNLookup) -> OpaquePointer?
        let start: (OpaquePointer, UnsafeMutableRawPointer, LDPSNGate, inout Bool) -> Bool
        let cancel: (OpaquePointer) -> Void
        let discard: (OpaquePointer) -> Bool
        var report: (String) -> Void = { _ in }

        static let native = Driver(prepare: { ticket, currentMAC, kbps, callbacks, lookup in
            ld_psn_prepare(ticket.access, Array(currentMAC), Array(ticket.mac),
                           Array(ticket.account), Array(ticket.boundAccount), Array(ticket.uid),
                           kbps, callbacks, lookup)
        }, start: { handle, context, callback, requested in
            ld_psn_start(handle, context, callback, &requested)
        }, cancel: { ld_psn_cancel($0) }, discard: { ld_stop($0, false) }, report: { saveReport($0) })

        /// Keep the latest PSN setup failure in a private local file. It can
        /// hold network details. Never display, attach or commit it.
        static func saveReport(_ note: String) {
            var bytes = [CChar](repeating: 0, count: 32769)
            let capacity = bytes.count
            var text = Date().ISO8601Format() + " " + note + "\n"
            if ld_psn_report(&bytes, capacity) > 0 { text += String(cString: bytes) }
            guard let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
                .appendingPathComponent("LumaDeck", isDirectory: true) else { return }
            try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let file = root.appendingPathComponent("psn-setup.log")
            try? FileManager.default.removeItem(at: file)
            _ = FileManager.default.createFile(atPath: file.path, contents: Data(text.utf8),
                                               attributes: [.posixPermissions: 0o600])
        }
    }

    func report(_ note: String) { driver.report(note) }

    private let driver: Driver
    private let lock = NSLock()
    private let lookup = DispatchGroup()
    private var cancelled = false
    private var pending: Task<Void, Never>?
    private var preparing: OpaquePointer?
    private var tried = false
    private var consumed = false
    // Only on the serial transport queue. A rejected selection can arrive
    // before start returns or while the session worker is joining.
    private var link: UUID?
    private var discardedMismatch = false

    init(driver: Driver = .native) { self.driver = driver }

    enum Outcome {
        case started(OpaquePointer)
        case local(Int32, LDRoute)
        case failed(requested: Bool)
        case cancelled
    }

    static func eligible(state: Int32, allowWake: Bool, sentWake: Bool, validation: Bool) -> Bool {
        state == 0 && allowWake && !sentWake && !validation
    }

    // Enter before scheduling so that a simultaneous stop always sees either
    // a cancelled lookup or a worker it must wait for.
    func resolve(_ account: PSNAccount, for registration: Registration, on queue: DispatchQueue,
                 completion: @escaping @Sendable (Result<PSNAccess?, Error>) -> Void) -> Bool {
        lock.withLock {
            guard !cancelled, !tried else { return false }
            tried = true
            lookup.enter()
            pending = Task.detached(priority: .userInitiated) { [self] in
                defer { lookup.leave() }
                let result: Result<PSNAccess?, Error>
                do { result = .success(try await account.access(for: registration)) }
                catch { result = .failure(error) }
                queue.async { [self] in
                    if !lock.withLock({ cancelled }) { completion(result) }
                }
            }
            return true
        }
    }

    private final class Gate {
        let check: (Bool) -> Bool
        init(_ check: @escaping (Bool) -> Bool) { self.check = check }
    }

    func start(_ ticket: PSNAccess, for registration: Registration, kbps: UInt32,
               callbacks: LDCallbacks, recheck: @escaping () -> (state: Int32, route: LDRoute),
               requesting: @escaping () -> Void) -> Outcome {
        let allowed = lock.withLock {
            guard !cancelled, !consumed else { return false }
            consumed = true
            return true
        }
        guard allowed else { return .cancelled }
        let lookup = LDPSNLookup(context: Unmanaged.passUnretained(self).toOpaque(), cancelled: { pointer in
            let connection = Unmanaged<PSNConnection>.fromOpaque(pointer!).takeUnretainedValue()
            return connection.lock.withLock { connection.cancelled }
        })
        guard registration.valid, ticket.mac == registration.mac, ticket.account == ticket.boundAccount,
              ticket.account.count == 8, ticket.uid.count == 32, ticket.expires.timeIntervalSinceNow > 0,
              !ticket.access.isEmpty, !ticket.access.utf8.contains(0),
              let handle = driver.prepare(ticket, registration.mac, kbps, callbacks, lookup)
        else { return lock.withLock { cancelled } ? .cancelled : .failed(requested: false) }
        link = ticket.link
        let published = lock.withLock {
            guard !cancelled else { return false }
            preparing = handle
            return true
        }
        guard published else {
            discardedMismatch = driver.discard(handle)
            return .cancelled
        }
        var local: (state: Int32, route: LDRoute)?
        let gate = Gate { [self] finalCheck in
            guard !lock.withLock({ cancelled }) else { return false }
            if finalCheck {
                let reply = recheck()
                if reply.state != 0 { local = reply; return false }
                guard !lock.withLock({ cancelled }), ticket.expires.timeIntervalSinceNow > 0 else {
                    return false
                }
                requesting()
            }
            return true
        }
        var requested = false
        let started = withExtendedLifetime(gate) {
            driver.start(handle, Unmanaged.passUnretained(gate).toOpaque(), { context, finalCheck in
                Unmanaged<Gate>.fromOpaque(context!).takeUnretainedValue().check(finalCheck)
            }, &requested)
        }
        let stopped = lock.withLock {
            preparing = nil
            return cancelled
        }
        if started && !stopped { return .started(handle) }
        discardedMismatch = driver.discard(handle)
        if stopped { return .cancelled }
        if let local, !requested { return .local(local.state, local.route) }
        return .failed(requested: requested)
    }

    // The next attempt may start as soon as retirement completes. Wait until
    // the old link has been disabled before allowing that transition.
    func joined(mismatch: Bool, account: PSNAccount?, done: @escaping @Sendable () -> Void) {
        guard mismatch || discardedMismatch, let link, let account else { done(); return }
        Task.detached {
            // If Keychain is locked the actor also keeps a local refusal.
            try? await account.reject(link)
            done()
        }
    }

    func cancel(on queue: DispatchQueue, finished: @escaping @Sendable () -> Void) {
        let job = lock.withLock {
            cancelled = true
            // Only this call may cross the serial transport queue. The handle
            // cannot be unpublished and destroyed while we hold this lock.
            if let preparing { driver.cancel(preparing) }
            return pending
        }
        job?.cancel()
        lookup.notify(queue: queue, execute: finished)
    }
}
