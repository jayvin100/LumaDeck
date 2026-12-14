import AppKit
import CTransport
import QuartzCore
import Network

@main
@MainActor
final class Application: NSObject, NSApplicationDelegate {
    static func main() {
        signal(SIGPIPE, SIG_IGN)
        // No window, renderer, Connect, console request, wake or retry.
        if case .checkPSN(let renew) = Launch(Array(CommandLine.arguments.dropFirst()), allowMeasurement: false) {
            Task.detached { exit(await PSNCheck.run(renew: renew)) }
            dispatchMain()
        }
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
    private let network = NWPathMonitor()
    private var retryLimit: UInt32 = 20_000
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
    private var psn: PSNAccount?
    private var accountTask: Task<Void, Never>?
    private var signInOffer: (attempt: UInt64, reason: Attempt.SignIn)?
    private var lastFailure: String?
    private var awaitingLogin: UInt64?
    private var status = "Pair a console or open an offline replay."
    private var timer: Timer?
    private let playback = Quality.playback
    private var automated = false
    private var validation = false
    private var awaitingAdoption = false
    private var checkTicks = 0
    private var wakeCheck = WakeCheck()
    private var authorizedCheckQuit = false
    private var trial: PlaybackTrial?
    private lazy var recorder = PlaybackRecorder(telemetry: telemetry)
    private var firstFrame = FirstFrame()
    private var delivery = DisplayHealth()
    private var reportTimings = false
    private var offline = false
    private var activity: NSObjectProtocol?
    private var loginTicket = 0
    private var launchContext = Telemetry.LaunchContext()
    private lazy var controller = Gamepad(status: { [weak self] in self?.shell.setController($0) })
    private lazy var measure: Measure = { [telemetry] event, sequence, arrival, generation in
        telemetry.record(event, sequence: sequence, arrival: arrival, generation: generation)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = Array(CommandLine.arguments.dropFirst())
        guard let launch = Launch(args, allowMeasurement: ProcessInfo.processInfo.environment["LUMADECK_BENCHMARK"] == "1")
        else { Self.abortRun("Invalid launch arguments. No connection attempted.") }
        if launch == .checkRouter {
            // No renderer, pairing load, Connect, replay, wake or retry handlers.
            shell.onQuit = { NSApp.terminate(nil) }
            shell.onDisconnect = { NSApp.terminate(nil) }
            shell.showHome("Checking the router only…", paired: false, busy: true)
            shell.show()
            checkRouter(standalone: true)
            return
        }
        if launch == .importAway {
            do {
                guard let file = try FileHandle.standardInput.read(upToCount: 12 * 1024 * 1024 + 1),
                      let saved = try Pairing.load() else { Self.abortRun("Pairing or router export unavailable.") }
                try Away.save(file, for: saved, replace: false)
                Self.note("Saved Away from Home locally. No connection attempted.")
                exit(0)
            } catch Away.Problem.invalid { Self.abortRun("The router export could not be validated.") }
            catch Away.Problem.carrierShared { Self.abortRun("The router uses carrier-grade NAT. No connection saved.") }
            catch Away.Problem.unavailable { Self.abortRun("Router endpoint is private or shared. Check home internet reachability.") }
            catch { Self.abortRun("Could not import. Check the local pairing or replace the existing entry in the app.") }
        }
        validation = launch == .wakeCheck || launch == .standby
        if case .replay(_, let measure) = launch {
            automated = true
            reportTimings = measure
        }
        offline = automated || launch == .offline
        shell.onTrial = { [weak self] in self?.beginTrial() }
        shell.onShowDiagnostics = { [weak self] in self?.updateDiagnostics(CACurrentMediaTime()) }
        if launch == .normal {
            network.start(queue: work)
            psn = PSNAccount.provisioned()
            shell.onPSNSignIn = { [weak self] window, action in
                self?.updatePSN(PSNBrowser(window: window), action: action)
            }
            shell.onForgetPSN = { [weak self] in self?.updatePSN(nil) }
            shell.onAway = { [weak self] url in self?.updateAway(url) }
            shell.onCheckRouter = { [weak self] in self?.checkRouter(standalone: false) }
        }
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
        shell.onReplay = { [weak self] in self?.openReplay($0) }
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(sleep), name: NSWorkspace.willSleepNotification, object: nil)
        center.addObserver(self, selector: #selector(sleep), name: NSWorkspace.willPowerOffNotification, object: nil)
        center.addObserver(self, selector: #selector(wake), name: NSWorkspace.didWakeNotification, object: nil)
        shell.showHome("Preparing video…", paired: false, busy: true)
        shell.show(passive: automated || validation)
        do {
            renderer = try Renderer(layer: shell.layer, measure: measure) { [weak self] id, message in
                DispatchQueue.main.async {
                    guard let self, self.generation == id else { return }
                    self.failed(message)
                }
            }
        } catch {
            failed("Metal setup failed. \(error.localizedDescription)")
            return
        }
        shell.onHeadroom = { [weak self] in self?.renderer?.setHeadroom($0) }
        renderer?.setHeadroom(shell.headroom)
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
        if case .replay(let path, _) = launch {
            openReplay(URL(fileURLWithPath: path))
            DispatchQueue.main.asyncAfter(deadline: .now() + 90) {
                Self.abortRun("Replay did not finish within 90 seconds.")
            }
        } else if validation {
            beginCheck(probeOnly: launch == .standby)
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
        guard machine.isBusy else {
            recorder.archive.flush()
            return .terminateNow
        }
        let stale = attempt?.health.stale(CACurrentMediaTime()) == true
        let mayRest = explicitQuit && !sleeping && !stale && (!validation || authorizedCheckQuit)
        handle(mayRest ? .quit : .terminate)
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
                state = ld_probe(configured.host, Array(configured.mac), ld_route(configured.host))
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
                self.handle(.connect)
            }
        }
    }

    nonisolated private static func note(_ line: String) {
        FileHandle.standardOutput.write(Data(("LumaDeck check · " + line + "\n").utf8))
    }

    private func home(_ message: String? = nil, offerSignIn: Bool = false) {
        if let message { status = message }
        shell.showHome(status, paired: registration != nil, busy: locked || machine.isBusy, offerSignIn: offerSignIn)
    }

    private func cancelSetup() {
        signInOffer = nil
        accountTask?.cancel()
        accountTask = nil
        shell.dismissPSNSelection()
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
            let beforeRead = CACurrentMediaTime()
            let result = Result { try Pairing.load() }
            let elapsed = CACurrentMediaTime() - beforeRead
            DispatchQueue.main.async {
                guard let self, self.operation == token else { return }
                self.launchContext.recordRead(seconds: elapsed)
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
        guard !offline && !validation else { home("Pairing is disabled in offline mode."); return }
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

    // The settings action only links. The lobby offers a separate, explicit
    // Link and Connect confirmation after the user selects the paired PS5.
    private func updatePSN(_ browser: PSNBrowser?, action: PSNLinkAction = .link) {
        guard idle, !offline, !validation, let psn, let registration else { return }
        shell.show()
        operation &+= 1
        let token = operation
        locked = true
        home(browser == nil ? "Removing PSN sign-in…" : "Waiting for PlayStation sign-in…")
        accountTask = Task { [weak self] in
            let message: String
            var connectAfterLink = false
            do {
                if let browser {
                    if try await !psn.configured() {
                        guard let self, self.operation == token, let client = await self.shell.askPSNClient(),
                              self.operation == token else { throw PSNProblem.cancelled }
                        try await psn.configure(client)
                    }
                    try await psn.link(registration, present: { [weak self] url in
                        guard self?.operation == token else { throw CancellationError() }
                        let answer = try await browser.open(url)
                        try Task.checkCancellation()
                        guard self?.operation == token else { throw CancellationError() }
                        self?.home("Checking your PS5 list…")
                        return answer
                    }, select: { [weak self] names in
                        guard let self, self.operation == token,
                              let choice = await self.shell.choosePS5(names, action: action),
                              self.operation == token else { throw PSNProblem.cancelled }
                        return choice
                    })
                    connectAfterLink = action == .linkAndConnect
                    message = "PS5 linked. Choose Connect when you’re ready to play."
                } else {
                    try await psn.remove()
                    message = "PSN sign-in removed. Local pairing is unchanged."
                }
            } catch is CancellationError { message = PSNProblem.cancelled.message }
            catch PSNProblem.client {
                // Ask for the values again on the next sign-in.
                try? await psn.configure(nil)
                message = PSNProblem.client.message
            }
            catch { message = (error as? PSNProblem ?? .unavailable).message }
            guard let self, self.operation == token, !self.terminating else { return }
            self.accountTask = nil
            self.locked = false
            if connectAfterLink, !Task.isCancelled, self.registration == registration, self.idle {
                self.connect()
            } else {
                self.home(message)
            }
        }
    }

    private func checkRouter(standalone: Bool) {
        guard standalone || (idle && !offline && !validation) else { return }
        let token = operation
        guard let selected = shell.routerExport(), operation == token, !terminating else {
            if standalone { NSApp.terminate(nil) }
            return
        }
        let cancellation = PairCancellation()
        pendingPair = cancellation
        locked = true
        home("Waiting for a WireGuard handshake…")
        work.async { [weak self] in
            let result = Result { () -> (Data, Int32) in
                let bytes = try Away.routerConfiguration(Away.read(selected.url), override: selected.host)
                return (bytes, try Away.checkRouter(bytes, cancelled: { cancellation.cancelled }))
            }
            DispatchQueue.main.async {
                guard let self, self.operation == token, !self.terminating else { return }
                self.pendingPair = nil
                let alert = NSAlert()
                alert.addButton(withTitle: "Done")
                switch result {
                case let .success((bytes, family)):
                    alert.messageText = "Router authenticated over IPv\(family)"
                    alert.informativeText = """
                    Your router replied from this network. The PS5 was never contacted.

                    Save to replace the Away connection in Keychain for your paired PS5. Local pairing stays unchanged.
                    """
                    alert.addButton(withTitle: "Save Connection")
                    if alert.runModal() == .alertSecondButtonReturn, self.operation == token {
                        let confirmation = NSAlert()
                        do {
                            guard let saved = try Pairing.load() else { throw Away.Problem.invalid }
                            try Away.save(bytes, for: saved, replace: true)
                            confirmation.messageText = "Home connection saved"
                        } catch Away.Problem.invalid {
                            confirmation.messageText = "Check your pairing and the networks allowed by the export."
                        } catch {
                            confirmation.messageText = "Keychain couldn’t save the home connection."
                        }
                        confirmation.runModal()
                    }
                case .failure(let error):
                    alert.messageText = "Router check unsuccessful"
                    switch error {
                    case Away.Problem.noHandshake:
                        alert.informativeText = "No authenticated reply on this network. Check the address, UDP access and fresh peer. The PS5 was never contacted."
                    case Away.Problem.carrierShared, Away.Problem.unavailable:
                        alert.informativeText = "No usable public address. Check the router’s global IPv6 address or DNS name."
                    default:
                        alert.informativeText = "Check the WireGuard export and optional router address."
                    }
                    alert.runModal()
                }
                if standalone { NSApp.terminate(nil) }
                else if self.operation == token {
                    self.locked = false
                    self.home("Router check finished. Your PS5 was left alone.")
                }
            }
        }
    }

    private func updateAway(_ url: URL?) {
        guard idle, !offline, !validation, let registration else { return }
        locked = true
        let token = operation
        home(url == nil ? "Removing home connection…" : "Checking router export…")
        work.async { [weak self] in
            // Decode on the worker. A cancelled (or superseded) operation
            // must never commit its result, even if Vision completes later.
            let prepared = Result { try url.map { try Away.configuration(Away.read($0)) } }
            DispatchQueue.main.async {
                guard let self, self.operation == token, !self.terminating else { return }
                self.locked = false
                do {
                    if let data = try prepared.get() {
                        try Away.save(data, for: registration, replace: true)
                        self.home("Home connection saved. Choose Connect to try your PS5.")
                    } else {
                        try Away.remove()
                        self.home("Home connection removed. Your PS5 pairing is unchanged.")
                    }
                } catch Away.Problem.unreadable {
                    self.home("Keychain could not update the home connection.")
                } catch Away.Problem.carrierShared {
                    self.home("This address is shared (CGNAT). Use Check Home Router with a fresh peer and your router’s public IPv6 address or DNS name.")
                } catch Away.Problem.unavailable {
                    self.home("Your router exported a private or shared address. Check whether it has a public internet address.")
                } catch {
                    self.home("Choose a WireGuard file or QR image for your home network that includes the paired PS5.")
                }
            }
        }
    }

    private func connect() {
        guard !offline, !validation, idle, registration != nil else { return }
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
                signInOffer = nil
                // Automatic retries keep the reason that started them.
                if mayWake { lastFailure = nil }
                guard let registration else { handle(.lost(id, retryable: false)); return }
                if mayWake { retryLimit = 20_000 }
                launchContext.stream = nil
                home("Looking for your PS5…")
                restricted = false
                wakeCheck = WakeCheck()
                checkTicks = 0
                authorizedCheckQuit = false
                let health = MediaHealth()
                let session = Attempt(id: id, health: health, decoder: makeDecoder(health: health),
                                      validation: validation, psnAccount: psn) { [weak self] notice in
                    DispatchQueue.main.async { self?.receive(notice, id: id) }
                }
                attempt = session
                prepareVideo { [weak self, weak session] in
                    guard let self, let session, self.attempt === session else { return }
                    let monitor = self.network
                    session.start(registration, allowWake: mayWake, metered: {
                        let path = monitor.currentPath
                        return path.status != .satisfied || path.isExpensive || path.isConstrained
                    }, retryLimit: self.retryLimit)
                }
            case .stop(let id, let rest):
                let session = attempt
                controller.stop()
                recorder.freeze(attempt: attempt)
                attempt = nil
                wakeCheck = WakeCheck()
                authorizedCheckQuit = false
                loginTicket += 1
                endVideo()
                awaitingLogin = nil
                shell.dismissLogin()
                if !terminating { shell.showHome("Closing session…", paired: registration != nil, busy: true) }
                guard let session else { stopped(id); return }
                session.stop(rest: rest) { [weak self] in
                    DispatchQueue.main.async { self?.stopped(id) }
                }
            case .schedule(let id, let delay):
                // Keep the reason on screen. A bare retry message hides it.
                let reason = lastFailure ?? "Connection unavailable."
                home(reason + " Retrying in \(Int(delay)) s…")
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.handle(.retry(id)) }
            case .exit:
                let archive = recorder.archive
                work.async {
                    archive.flush()
                    DispatchQueue.main.async { NSApp.reply(toApplicationShouldTerminate: true) }
                }
            }
        }
    }

    private func stopped(_ id: UInt64, remaining: Int = 10) {
        // Allow up to 250 ms for outstanding presentation callbacks. Never
        // delay the actual transport stop or the console rest request.
        guard recorder.finish(force: remaining == 0) else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.025) { [weak self] in
                self?.stopped(id, remaining: remaining - 1)
            }
            return
        }
        handle(.stopped(id))
        if !machine.isBusy && !terminating {
            if validation { Self.abortRun("Validation stopped without an authorized quit.") }
            // Only an explicit click can open the browser. Wait for the
            // attempt to join, and discard any invitation cancelled by sleep.
            if let offer = signInOffer, offer.attempt == id {
                signInOffer = nil
                if idle && network.currentPath.status == .satisfied {
                    home(offer.reason.message, offerSignIn: true)
                    return
                }
            }
            home()
        }
    }

    private func receive(_ notice: Attempt.Notice, id: UInt64) {
        guard attempt?.id == id, !terminating else { return }
        switch notice {
        case .online:
            loginTicket += 1
            awaitingLogin = nil
            shell.dismissLogin()
            let now = CACurrentMediaTime()
            attempt?.health.reset(now)
            delivery.reset(now)
            if validation { wakeCheck.connected(id, at: now) }
            handle(.connected(id))
            if validation { Self.note("Connected with controller input disabled.") }
            else if let attempt {
                controller.start { [weak attempt] in attempt?.input($0) }
                startRecording()
            }
            reconcileVideo()
        case .pin:
            launchContext.pinRequests += 1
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
            guard restricted != value else { return }
            if value {
                handle(.playback(id, lastPresented: nil))
                finishRecording()
                cancelTrial()
            }
            restricted = value
            decoded = false
            let now = CACurrentMediaTime()
            firstFrame.reset(since: value ? .infinity : now)
            delivery.reset(now)
            attempt?.health.reset(now)
            if !value { startRecording() }
            reconcileVideo()
        case .tryingAway: home("Checking Away from Home…")
        case .request(let stream):
            launchContext.stream = stream
            home("Connecting · " + stream.label)
        case .waking:
            if validation {
                wakeCheck.woke(id)
                Self.note("Wake requested.")
            }
            home("Waking your PS5…")
        case .lost(let message, let retry, let signIn):
            if validation { Self.note(message) }
            if let signIn, psn != nil, !offline, !validation, !sleeping,
               launchContext.stream == nil, network.currentPath.status == .satisfied {
                signInOffer = (id, signIn)
            }
            if retry, machine.isConnected, let stream = launchContext.stream, let health = attempt?.health {
                let video = health.videoTotals()
                retryLimit = stream.retryLimit(frames: health.receiveSnapshot.work.receiver.frames,
                                               lost: video.lost, failedRepairs: video.fecFailures)
            }
            // A retry only repeats the local search. Its miss must not
            // replace the first reason. A final answer always does.
            if lastFailure == nil || !retry { lastFailure = message }
            status = lastFailure ?? message
            handle(.lost(id, retryable: retry && signInOffer == nil && !validation && launchContext.stream?.path != .psn))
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
            shell.showVideo(fullscreen: attempt != nil && !validation)
        }
    }

    private func makeDecoder(health: MediaHealth? = nil) -> VideoDecoder {
        decoded = false
        generation &+= 1
        let id = generation
        renderer?.reset(generation: id)
        let first = FirstFrame()
        firstFrame = first
        return VideoDecoder(generation: id, measure: measure, output: { [weak self, renderer] frame in
            health?.picture(CACurrentMediaTime())
            renderer?.offer(frame)
            if first.claim(arrival: frame.arrival) {
                DispatchQueue.main.async {
                    guard let self, self.generation == id, first.includes(frame.arrival) else { return }
                    self.decoded = true
                    if self.validation, let info = try? VideoColor(frame) {
                        let size = "\(CVPixelBufferGetWidth(frame.buffer))×\(CVPixelBufferGetHeight(frame.buffer))"
                        Self.note("Hardware HEVC \(size), P010 \(info.lumaFormat == .r16Unorm), PQ \(info.output.hdr).")
                    }
                    self.reconcileVideo()
                }
            }
        }, failure: { [weak self] error in
            DispatchQueue.main.async {
                guard let self, self.generation == id else { return }
                if let session = self.attempt, self.machine.isConnected {
                    // Decoder output may fail after transport accepted the picture.
                    // Rebuild through the existing bounded, no-wake recovery path.
                    self.receive(.lost(error, retry: true), id: session.id)
                } else {
                    self.failed(error)
                }
            }
        })
    }

    private func prepareVideo(_ ready: @escaping @MainActor () -> Void) {
        let id = generation
        telemetry.reset(generation: id, quality: playback)
        renderer?.prepare(playback) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == id, !self.terminating else { return }
                self.activity = ProcessInfo.processInfo.beginActivity(
                    options: [.userInitiated, .idleDisplaySleepDisabled], reason: "Playing video")
                ready()
            }
        }
    }

    private func endVideo() {
        cancelTrial()
        if let activity { ProcessInfo.processInfo.endActivity(activity); self.activity = nil }
        generation &+= 1
        renderer?.reset(generation: generation)
        restricted = false
    }

    private func startRecording() {
        guard !offline, !validation, !terminating, !restricted, machine.isConnected,
              let attempt, replay == nil else { return }
        recorder.start(attempt: attempt, launch: launchContext)
        shell.recordingStatus(recorder.menuTitle)
    }

    private func finishRecording() {
        guard recorder.active else { return }
        recorder.stop(attempt: attempt)
        shell.recordingStatus(recorder.menuTitle)
    }

    private func beginTrial() {
        guard !automated, !validation, !restricted, decoded, trial == nil,
              machine.isConnected || replay != nil else { return }
        let start = telemetry.beginTrial()
        trial = PlaybackTrial(now: start, attempt: attempt)
        shell.trialBadge("Measuring · 60 s")
        // Allow final display callbacks to drain, keyed to the original input
        // timestamps. A later replay/connection cannot finish this trial.
        DispatchQueue.main.asyncAfter(deadline: .now() + Telemetry.trialDuration + 0.5) { [weak self] in
            self?.completeTrial(start: start)
        }
    }

    private func completeTrial(start: Double, retries: Int = 25) {
        guard let current = trial, current.start == start else { return }
        guard let window = telemetry.finishTrial(requireSettled: retries > 0) else {
            if retries > 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                    self?.completeTrial(start: start, retries: retries - 1)
                }
            }
            return
        }
        let report = current.report(now: CACurrentMediaTime(), attempt: self.attempt, video: window)
        self.trial = nil
        self.shell.trialBadge("Saving results…")
        let id = self.generation
        self.work.async { [weak self] in
            let message: String
            do {
                let root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                       appropriateFor: nil, create: true)
                try report.save(in: root.appendingPathComponent("LumaDeck", isDirectory: true))
                let state = report.settled ? "Saved" : "Saved incomplete"
                message = "\(state) · \(window.counts.presented) / \(window.counts.received) shown"
            } catch { message = "Could not save results" }
            DispatchQueue.main.async {
                guard let self, self.generation == id, self.trial == nil else { return }
                self.shell.trialBadge(message)
                DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
                    guard let self, self.generation == id, self.trial == nil else { return }
                    self.shell.trialBadge(nil)
                }
            }
        }
    }

    private func cancelTrial() {
        if trial != nil { _ = telemetry.finishTrial() }
        trial = nil
        shell.trialBadge(nil)
    }

    private func tick() {
        renderer?.setHeadroom(shell.headroom) // screen notifications can miss a brightness ramp
        if recorder.active {
            var display = shell.displaySample
            if let content = renderer?.contentPeak {
                display.peak = Double(content.nits)
                display.assumedPeak = !content.declared
            }
            recorder.tick(attempt: attempt, visible: display.visible, display: display)
        }
        if !offline && !validation { shell.recordingStatus(recorder.menuTitle) }
        guard attempt != nil || replay != nil else { return }
        let now = CACurrentMediaTime()
        if let attempt, machine.isConnected, !restricted, attempt.health.stale(now) || attempt.health.frozen(now) {
            receive(.lost("The console stopped sending media.", retry: true), id: attempt.id)
            return
        }
        if let start = trial?.start {
            if now < start + Telemetry.trialDuration {
                if let attempt { trial?.sampleRate(now: now, bytes: attempt.health.videoTotals().bytes) }
                trial?.sample(queued: attempt?.sound.queuedFrames ?? 0, visible: shell.expectsPresentation)
            }
            let remaining = Int(ceil(Telemetry.trialDuration - (now - start)))
            shell.trialBadge(remaining > 0 ? "Measuring · \(remaining) s" : "Finishing…")
        }
        let last = telemetry.lastPresentation(generation: generation, since: delivery.since)
        if let attempt, machine.isConnected {
            let visible = shell.expectsPresentation && !restricted
            if delivery.starved(now, visible: visible, last: last) {
                receive(.lost("Video stopped reaching the display.", retry: true), id: attempt.id)
                return
            }
            handle(.playback(attempt.id, lastPresented: visible ? last : nil))
        }
        if validation, machine.isConnected, !terminating, let attempt {
            checkTicks += 1
            if checkTicks == 1 || checkTicks.isMultiple(of: 5) {
                Self.note(telemetry.deliveryCounts() + " • PCM callbacks \(attempt.health.audioCallbacks) • underruns \(attempt.sound.underruns)")
            }
            if decoded, !restricted, !attempt.health.stale(now),
               wakeCheck.ready(attempt.id, now: now, lastPresentation: last) {
                if awaitingAdoption, let registration {
                    awaitingAdoption = false
                    do {
                        try Pairing.save(registration)
                        if try Pairing.load() == registration { Self.note("Confirmed independent local Keychain registration.") }
                        else { Self.note("Could not verify Keychain registration.") }
                    } catch { Self.note("Could not persist the local registration.") }
                }
                authorizedCheckQuit = true
                Self.note("Intentional connected quit. Requesting standby.")
                shell.onQuit()
                return
            }
            if checkTicks >= 45 {
                leave("Validation lacked fresh presentation evidence. No rest requested.")
                return
            }
        }
        // Maintain the bitrate sampling interval even with the overlay closed.
        if shell.diagnosticsVisible { updateDiagnostics(now) }
        else { _ = attempt?.health.videoSample(now) }
    }

    private func updateDiagnostics(_ now: Double) {
        let extras = attempt.map { session in
            let video = session.health.videoSample(now)
            let rate = video.mbps.map { String(format: "%.1f", $0) } ?? "—"
            let audio = session.sound
            let path = launchContext.stream.map { "\n\($0.label) · requested \($0.kbps / 1000) Mb/s" } ?? ""
            return path + "\nVideo \(rate) Mb/s · lost \(video.lost) · recovered \(video.recovered)" +
                   "\nAudio \(audio.status) · queued \(audio.queuedFrames) · gaps \(audio.underruns) · dropped frames \(audio.droppedFrames)"
        } ?? ""
        let light = renderer?.contentPeak.map {
            String(format: "\nHDR peak %.0f cd/m² (%@) · display headroom %.1f×", $0.nits,
                   $0.declared ? "declared" : "assumed", shell.headroom)
        } ?? ""
        shell.diagnostics(telemetry.snapshot() + extras + light)
    }

    private func openReplay(_ url: URL) {
        guard idle, !validation else { return }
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
        print(reportTimings ? report : "Offline \(playback.rawValue) • expected \(expected) • counts \(counts)")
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

final class FirstFrame: @unchecked Sendable {
    private let lock = NSLock()
    private var since = 0.0
    private var seen = false

    func reset(since: Double) {
        lock.withLock {
            self.since = since
            seen = false
        }
    }

    func includes(_ arrival: Double) -> Bool { lock.withLock { arrival >= since } }

    func claim(arrival: Double) -> Bool {
        lock.withLock {
            guard arrival >= since, !seen else { return false }
            seen = true
            return true
        }
    }
}
