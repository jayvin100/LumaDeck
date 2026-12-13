import AppKit
import CTransport
import QuartzCore

@main
@MainActor
final class Application: NSObject, NSApplicationDelegate {
    static func main() {
        signal(SIGPIPE, SIG_IGN)
        let app = NSApplication.shared
        let delegate = Application()
        app.setActivationPolicy(.regular)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    private let shell = Shell()
    private let telemetry = Telemetry()
    private let work = DispatchQueue(label: "LumaDeck.setup", qos: .userInitiated)
    private var renderer: Renderer?
    private var machine = SessionMachine()
    private var registration: Registration?
    private var attempt: Attempt?
    private var replay: Replay?
    private var generation: UInt64 = 0
    private var operation: UInt64 = 0
    private var locked = false
    private var sleeping = false
    private var explicitQuit = false
    private var terminating = false
    private var restricted = false
    private var decoded = false
    private var pendingPair: PairCancellation?
    private var awaitingLogin: UInt64?
    private var status = "Pair a console or open an offline replay."
    private var timer: Timer?
    private var requested = Quality.spatial
    private var applied = Quality.spatial
    private var automated = false
    private var validation = false
    private var awaitingAdoption = false
    private var checkTicks = 0
    private var reportTimings = false
    private var offline = false
    private var activity: NSObjectProtocol?
    private var loginTicket = 0
    private lazy var controller = Gamepad(
        send: { [weak self] in self?.attempt?.input($0) },
        status: { [weak self] in self?.shell.setController($0) }
    )
    private lazy var measure: Measure = { [telemetry] event, sequence, arrival, generation in
        telemetry.record(event, sequence: sequence, arrival: arrival, generation: generation)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = Array(CommandLine.arguments.dropFirst())
        validation = args == ["--verify-wake-and-quit"] || args == ["--verify-standby"]
        automated = args.contains("--smoke") || args.contains("--measure")
        reportTimings = args.contains("--measure")
        offline = automated || args.contains("--offline")
        shell.onConnect = { [weak self] in self?.connect() }
        shell.onPair = { [weak self] in self?.pair($0, $1, $2) }
        shell.onQuit = { [weak self] in
            self?.explicitQuit = true
            NSApp.terminate(nil)
        }
        shell.onDisconnect = { [weak self] in self?.leave() }
        shell.onLogin = { [weak self] code in
            guard let self, let attempt = self.attempt, self.awaitingLogin == attempt.id else { return }
            self.loginTicket += 1
            self.awaitingLogin = nil
            attempt.login(code)
        }
        shell.onQuality = { [weak self] mode in self?.choose(mode) }
        shell.onReplay = { [weak self] in self?.openReplay($0) }
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(sleep), name: NSWorkspace.willSleepNotification, object: nil)
        center.addObserver(self, selector: #selector(sleep), name: NSWorkspace.willPowerOffNotification, object: nil)
        center.addObserver(self, selector: #selector(wake), name: NSWorkspace.didWakeNotification, object: nil)
        if !offline, let preset = UserDefaults.standard.string(forKey: "quality"),
           let mode = Quality(rawValue: preset) { requested = mode }
        if automated {
            guard args.count == 3, ["--smoke", "--measure"].contains(args[0]),
                  let mode = Quality(rawValue: args[2]), mode != .adaptive,
                  !reportTimings || ProcessInfo.processInfo.environment["LUMADECK_BENCHMARK"] == "1"
            else { Self.abortRun("Expected --smoke FILE MODE or gated --measure FILE MODE.") }
            requested = mode
        }
        shell.setQuality(requested)
        shell.showHome("Preparing video…", paired: false, busy: true)
        shell.show(passive: automated || validation)
        do {
            renderer = try Renderer(layer: shell.layer, measure: measure) { [weak self] message in
                DispatchQueue.main.async { self?.failed(message) }
            }
        } catch {
            failed("Metal setup failed. \(error.localizedDescription)")
            return
        }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
        if automated {
            openReplay(URL(fileURLWithPath: args[1]))
            DispatchQueue.main.asyncAfter(deadline: .now() + 90) {
                Self.abortRun("Replay did not finish within 90 seconds.")
            }
        } else if validation {
            beginCheck(probeOnly: args == ["--verify-standby"])
        } else if offline {
            home("Offline mode. Open a raw HEVC replay.")
        } else {
            loadRegistration()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        shell.show()
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !terminating else { return .terminateLater }
        terminating = true
        cancelSetup()
        replay?.cancel()
        guard machine.isBusy else { return .terminateNow }
        let stale = attempt?.health.stale(CACurrentMediaTime()) == true
        handle(explicitQuit && !sleeping && !stale ? .quit : .terminate)
        return .terminateLater
    }

    // Only explicit, owner-coordinated launches use this path. An already
    // awake console is never taken over. The only input is the address and
    // nickname, supplied on standard input if LumaDeck has no saved pairing.
    private func beginCheck(probeOnly: Bool) {
        let configured: Registration
        do {
            if let saved = try Pairing.load() {
                configured = saved
            } else {
                guard let host = readLine(), let name = readLine() else { Self.abortRun("Missing console selection.") }
                configured = try LocalRegistration.matching(host: host, name: name)
                awaitingAdoption = true
            }
        } catch let problem as LocalRegistration.Failure {
            Self.abortRun("Local registration selection failed (\(problem)).")
        } catch { Self.abortRun("Could not access LumaDeck Keychain item.") }
        locked = true
        let token = operation
        home("Checking console standby…")
        work.async { [weak self] in
            var state: Int32 = 0
            for _ in 0..<(probeOnly ? 25 : 8) {
                state = ld_probe(configured.host, Array(configured.mac))
                if state == 2 || state == -1 || (state == 1 && !probeOnly) { break }
                Thread.sleep(forTimeInterval: 0.8)
            }
            guard state == 2 else {
                Self.abortRun(state == 1 ? "Console is awake. No command sent." :
                              state < 0 ? "Console identity mismatch." : "Console unavailable. No wake sent.")
            }
            Self.note("Verified matching standby response.")
            if probeOnly { exit(0) }
            DispatchQueue.main.async {
                guard let self, self.operation == token else { return }
                self.locked = false
                self.registration = configured
                self.connect()
            }
        }
    }

    nonisolated private static func note(_ line: String) {
        FileHandle.standardOutput.write(Data(("LumaDeck check · " + line + "\n").utf8))
    }

    private func home(_ message: String? = nil) {
        if let message { status = message }
        shell.showHome(status, paired: registration != nil, busy: locked || machine.isBusy)
    }

    private func cancelSetup() {
        pendingPair?.cancel()
        pendingPair = nil
        operation &+= 1
        locked = false
    }

    private var idle: Bool {
        !terminating && !sleeping && !locked && replay == nil && !machine.isBusy && renderer != nil
    }

    private func loadRegistration() {
        locked = true
        let token = operation
        home("Checking local pairing…")
        work.async { [weak self] in
            let result = Result { try Pairing.load() }
            DispatchQueue.main.async {
                guard let self, self.operation == token else { return }
                self.locked = false
                switch result {
                case .success(let value):
                    self.registration = value
                    if value != nil { self.connect() }
                    else { self.home("Pair your PS5 or open an offline replay.") }
                case .failure:
                    self.home("Could not read the pairing from Keychain. Unlock it and reopen LumaDeck.")
                }
            }
        }
    }

    private func pair(_ host: String, _ account: String, _ code: String) {
        guard !offline else { home("Pairing is disabled in offline mode."); return }
        guard idle else { return }
        locked = true
        let token = operation
        let cancellation = PairCancellation()
        pendingPair = cancellation
        home("Pairing with your PS5…")
        work.async { [weak self] in
            let result = Result { try Pairing.link(host: host, account: account, code: code, cancellation: cancellation) }
            DispatchQueue.main.async {
                guard let self, self.operation == token else { return }
                self.locked = false
                self.pendingPair = nil
                do {
                    let registration = try result.get()
                    try Pairing.save(registration)
                    self.registration = registration
                    self.connect()
                } catch Pairing.Problem.keychain {
                    self.home("The console accepted pairing, but Keychain could not save it.")
                } catch {
                    self.home("Pairing failed. Check the LAN address, account ID and current linking code.")
                }
            }
        }
    }

    private func connect() {
        guard !offline, idle, registration != nil else { return }
        handle(.connect)
    }

    private func leave(_ message: String = "Disconnected. The console was left on.") {
        cancelSetup()
        if let replay {
            replay.cancel()
            self.replay = nil
            endVideo()
        }
        status = message
        handle(.disconnect)
        home()
    }

    @objc private func sleep() {
        sleeping = true
        cancelSetup()
        if replay != nil { leave("Replay stopped.") }
        status = "Mac sleeping. Reconnect when ready."
        handle(.sleep)
    }

    @objc private func wake() {
        sleeping = false
        handle(.wake)
        home(registration == nil ? "Pair your PS5 or open a replay." : "Ready to reconnect.")
    }

    private func handle(_ event: SessionMachine.Event) {
        for effect in machine.accept(event) {
            switch effect {
            case .start(let id, let mayWake):
                guard let registration else { handle(.lost(id, retryable: false)); return }
                home("Looking for your PS5…")
                restricted = false
                let health = MediaHealth()
                let session = Attempt(id: id, health: health, decoder: makeDecoder(health: health)) { [weak self] notice in
                    DispatchQueue.main.async { self?.receive(notice, id: id) }
                }
                attempt = session
                prepareVideo { [weak self, weak session] in
                    guard let session, self?.attempt === session else { return }
                    session.start(registration, allowWake: mayWake)
                }
            case .stop(let id, let rest):
                let session = attempt
                attempt = nil
                controller.stop()
                loginTicket += 1
                endVideo()
                awaitingLogin = nil
                shell.dismissLogin()
                if !terminating { shell.showHome("Closing session…", paired: registration != nil, busy: true) }
                guard let session else { handle(.stopped(id)); return }
                session.stop(rest: rest) { [weak self] in
                    DispatchQueue.main.async {
                        guard let self else { return }
                        self.handle(.stopped(id))
                        if !self.machine.isBusy && !self.terminating { self.home() }
                    }
                }
            case .schedule(let id, let delay):
                home("Connection unavailable. Retrying in \(Int(delay)) s…")
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.handle(.retry(id)) }
            case .exit:
                DispatchQueue.main.async { NSApp.reply(toApplicationShouldTerminate: true) }
            }
        }
    }

    private func receive(_ notice: Attempt.Notice, id: UInt64) {
        guard attempt?.id == id, !terminating else { return }
        switch notice {
        case .online:
            loginTicket += 1
            awaitingLogin = nil
            shell.dismissLogin()
            attempt?.health.reset(CACurrentMediaTime())
            handle(.connected(id))
            if validation { Self.note("Connected with controller input disabled.") }
            else { controller.start() }
            reconcileVideo()
        case .pin:
            if validation { Self.note("Console requires local PIN entry.") }
            loginTicket += 1
            let ticket = loginTicket
            awaitingLogin = id
            shell.askLogin()
            DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in
                guard let self, self.loginTicket == ticket, self.attempt?.id == id else { return }
                self.leave("Console sign-in timed out.")
            }
        case .restricted(let value):
            restricted = value
            attempt?.health.reset(CACurrentMediaTime())
            reconcileVideo()
        case .waking:
            if validation { Self.note("Wake requested.") }
            home("Waking your PS5…")
        case .lost(let message, let retry):
            if validation { Self.note(message) }
            status = message
            handle(.lost(id, retryable: retry))
        case .triggers(let effects): controller.triggers(effects)
        case .rumble(let left, let right): controller.rumble(left: left, right: right)
        }
    }

    private func reconcileVideo() {
        switch VideoVisibility.resolve(online: machine.isConnected, replay: replay != nil,
                                       decoded: decoded, restricted: restricted) {
        case .restricted: home("This screen is unavailable in Remote Play.")
        case .waiting: if machine.isConnected { home("Connected. Waiting for video…") }
        case .visible:
            if awaitingAdoption && machine.isConnected, let registration {
                awaitingAdoption = false
                do {
                    try Pairing.save(registration)
                    if try Pairing.load() == registration { Self.note("Confirmed independent local Keychain registration.") }
                    else { Self.note("Could not verify Keychain registration.") }
                } catch { Self.note("Could not persist the local registration.") }
            }
            shell.showVideo(fullscreen: attempt != nil && !validation)
        }
    }

    private func makeDecoder(health: MediaHealth? = nil) -> VideoDecoder {
        decoded = false
        generation &+= 1
        let id = generation
        renderer?.reset(generation: id)
        let first = FirstFrame()
        return VideoDecoder(generation: id, measure: measure, output: { [weak self, renderer] frame in
            health?.picture(CACurrentMediaTime())
            renderer?.offer(frame)
            if first.claim() {
                DispatchQueue.main.async {
                    guard let self, self.generation == id else { return }
                    self.decoded = true
                    if self.validation, let info = try? VideoColor(frame) {
                        let size = "\(CVPixelBufferGetWidth(frame.buffer))×\(CVPixelBufferGetHeight(frame.buffer))"
                        Self.note("Hardware HEVC \(size), P010 \(info.lumaFormat == .r16Unorm), PQ \(info.output.hdr).")
                    }
                    self.reconcileVideo()
                }
            }
        }, failure: { [weak self] error in
            DispatchQueue.main.async { if self?.generation == id { self?.failed(error) } }
        })
    }

    private func prepareVideo(_ ready: @escaping @MainActor () -> Void) {
        let id = generation
        telemetry.reset(generation: id, quality: requested)
        applied = telemetry.recommendedQuality()
        renderer?.prepare(applied) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == id, !self.terminating else { return }
                self.activity = ProcessInfo.processInfo.beginActivity(
                    options: [.userInitiated, .idleDisplaySleepDisabled], reason: "Playing video")
                ready()
            }
        }
    }

    private func endVideo() {
        if let activity { ProcessInfo.processInfo.endActivity(activity); self.activity = nil }
        generation &+= 1
        renderer?.reset(generation: generation)
        restricted = false
    }

    private func choose(_ mode: Quality) {
        guard !automated else { shell.setQuality(requested); return }
        requested = mode
        if !offline { UserDefaults.standard.set(mode.rawValue, forKey: "quality") }
        telemetry.reset(generation: generation, quality: requested, rejectEarlier: true)
        if attempt != nil || replay != nil { tick() }
    }

    private func tick() {
        guard attempt != nil || replay != nil else { return }
        let now = CACurrentMediaTime()
        if let attempt, machine.isConnected, !restricted, attempt.health.stale(now) || attempt.health.frozen(now) {
            receive(.lost("The console stopped sending media.", retry: true), id: attempt.id)
            return
        }
        let next = telemetry.recommendedQuality()
        if applied != next { applied = next; renderer?.setQuality(next) }
        if validation, machine.isConnected, !terminating, let attempt {
            checkTicks += 1
            if checkTicks == 1 || checkTicks.isMultiple(of: 5) {
                Self.note(telemetry.deliveryCounts() + " • PCM callbacks \(attempt.health.audioCallbacks) • underruns \(attempt.sound.underruns)")
            }
            if checkTicks >= 12 && decoded && !restricted && !attempt.health.stale(now) {
                Self.note("Intentional connected quit. Requesting standby.")
                shell.onQuit()
                return
            }
        }
        let audio = attempt.map { "\nAudio gaps \($0.sound.underruns)  ·  dropped samples \($0.sound.droppedFrames)" } ?? ""
        shell.diagnostics(telemetry.snapshot() + audio)
    }

    private func openReplay(_ url: URL) {
        guard idle else { return }
        locked = true
        let token = operation
        home("Preparing offline replay…")
        work.async { [weak self] in
            let result = Result { try Replay(url: url) }
            DispatchQueue.main.async {
                guard let self, token == self.operation else { return }
                self.locked = false
                do { try self.play(result.get()) }
                catch { self.failed("Cannot open replay. \(error.localizedDescription)") }
            }
        }
    }

    private func play(_ player: Replay) {
        replay = player
        let decoder = makeDecoder()
        let id = generation
        prepareVideo { [weak self] in
            guard let self else { return }
            player.play(loop: !self.automated, submit: { bytes, time in
                decoder.push(bytes, arrival: time)
            }, ended: { [weak self] in
                decoder.finish()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    guard let self, self.generation == id else { return }
                    if self.automated { self.finishRun(expected: player.count) }
                    else { self.leave("Replay ended.") }
                }
            })
        }
    }

    private func finishRun(expected: Int, remaining: Int = 30) {
        let report = telemetry.report()
        guard let root = try? JSONSerialization.jsonObject(with: Data(report.utf8)) as? [String: Any],
              let counts = root["counts"] as? [String: Int] else { Self.abortRun("Invalid report.") }
        let settled = Self.settled(counts, expected: expected)
        if !settled && remaining > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [self] in
                finishRun(expected: expected, remaining: remaining - 1)
            }
            return
        }
        let valid = settled && counts["received"] == expected && counts["decoded"] == expected &&
            counts["failed"] == 0 && counts["rejected"] == 0 && (counts["presented"] ?? 0) > 0 &&
            counts["completed"] == counts["submitted"]
        print(reportTimings ? report : "Offline \(requested.rawValue) • expected \(expected) • counts \(counts)")
        exit(valid ? 0 : 1)
    }

    nonisolated static func settled(_ counts: [String: Int], expected: Int) -> Bool {
        guard let submitted = counts["submitted"], let presented = counts["presented"],
              let skipped = counts["skipped"], let replaced = counts["replaced"] else { return false }
        return submitted == counts["completed"] && submitted == presented + skipped &&
               submitted + replaced == expected && counts["decoded"] == expected
    }

    private func failed(_ message: String) {
        if validation { Self.note(message) }
        if automated { Self.abortRun(message) }
        leave(message)
    }

    nonisolated private static func abortRun(_ message: String) -> Never {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        exit(1)
    }
}

private final class FirstFrame: @unchecked Sendable {
    private let lock = NSLock()
    private var seen = false
    func claim() -> Bool {
        lock.withLock {
            defer { seen = true }
            return !seen
        }
    }
}
