import AppKit
import Foundation
import QuartzCore
import IOKit

extension Bundle { static var module: Bundle { .main } }

func stop(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

// This queue exclusively owns decoder input and finish. Sleep once per
// source, incorporating the artificial delay into the original deadline.
final class DecoderInput: @unchecked Sendable {
    private let decoder: VideoDecoder
    private let count: Int
    private let profile: Profile
    private let admit: (Int, Int, Bool) -> Void
    private let queue = DispatchQueue(label: "LumaDeck.Presentation.Input", qos: .userInteractive)

    /// `admit` receives each picture's index, encoded size and keyframe flag just after its arrival is stamped.
    init(_ decoder: VideoDecoder, count: Int, profile: Profile, admit: @escaping (Int, Int, Bool) -> Void) {
        self.decoder = decoder
        self.count = count
        self.profile = profile
        self.admit = admit
    }

    func start(_ player: Replay, ended: @escaping @Sendable () -> Void) {
        queue.async { [self] in
            var scale = mach_timebase_info_data_t()
            guard mach_timebase_info(&scale) == KERN_SUCCESS, scale.numer > 0, scale.denom > 0
            else { stop("Mach timebase unavailable") }
            let origin = mach_absolute_time()
            for index in 0..<count {
                let deadline = origin + profile.deadlineNS(at: index) * UInt64(scale.denom) / UInt64(scale.numer)
                while mach_absolute_time() < deadline {
                    let result = mach_wait_until(deadline)
                    if result != KERN_SUCCESS && result != KERN_ABORTED { stop("Source clock failed") }
                }
                guard player.withUnit(at: index, { unit in
                    let arrival = CACurrentMediaTime()
                    admit(index, unit.count, SizeRule.keyframe(unit))
                    return decoder.push(unit, arrival: arrival)
                }) else { stop("Decoder stopped during replay") }
            }
            decoder.finish()
            ended()
        }
    }
}

struct Load: Encodable {
    let thermal: Int
    let deviceUtilizationPercent: Int?
    let peakResidentBytes: Int64
    let seconds, cpuSeconds: Double
    let lowPower, pointerMoved: Bool
    let headroom: Float

    init(headroom: Float, pointerMoved: Bool) {
        self.headroom = headroom
        self.pointerMoved = pointerMoved
        lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        seconds = CACurrentMediaTime()
        thermal = ProcessInfo.processInfo.thermalState.rawValue
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { stop("Process counters unavailable") }
        func duration(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1e6 }
        cpuSeconds = duration(usage.ru_utime) + duration(usage.ru_stime)
        peakResidentBytes = Int64(usage.ru_maxrss)
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AGXAccelerator"))
        if service != 0 {
            defer { IOObjectRelease(service) }
            let stats = IORegistryEntryCreateCFProperty(service, "PerformanceStatistics" as CFString,
                                                        kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any]
            deviceUtilizationPercent = stats?["Device Utilization %"] as? Int
        } else { deviceUtilizationPercent = nil }
    }
}

@MainActor
final class DisplayTrial: NSObject, NSApplicationDelegate {
    private let setup: DisplaySetup
    private var shell: Shell?
    private var extent = CGSize.zero

    init(_ setup: DisplaySetup) { self.setup = setup }

    var window: NSWindow!
    var feed: Feed!
    var link: CADisplayLink?
    var activity: NSObjectProtocol?
    var samples: [Load] = []
    var layer = CAMetalLayer()
    private let badgeLayout = ProcessInfo.processInfo.environment["LUMADECK_LAB_BADGE"] == "1"
    private var badge: NSTextField?
    var ticks: [(time: Double, period: Double)] = []
    var observedWindow = false
    private var returningToDesktop = false
    var player: Replay!
    var trial: Trial!
    private var mode: Quality!
    let args = CommandLine.arguments
    let warmup = 120
    var bench: Bool { args[1] == "bench" }
    private let verifyHandoff = ProcessInfo.processInfo.environment["LUMADECK_LAB_HANDOFF"] == "1"
    private var headroom: () -> Void = {}
    private var lastHeadroom: Float = 0
    private var lastPointer: NSPoint?
    private let recordPath = ProcessInfo.processInfo.environment["LUMADECK_LAB_RECORD"]

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let trial = Trial(args), args[1] == "verify" || (bench && ProcessInfo.processInfo.environment["LUMADECK_BENCHMARK"] == "1"),
              let mode = Quality(rawValue: Challenger(rawValue: args[2]) == nil ? args[2] : "Direct") else { stop("Use run.sh with a supported mode") }
        self.trial = trial
        self.mode = mode
        Trial.verify()
        Delivery.verifyAccounting()
        ColorOutput.labSystemToneMap = setup.systemToneMap
        if setup.fullscreen {
            let shell = Shell()
            self.shell = shell
            layer = shell.layer
            guard let window = shell.labSurface.window else { stop("Missing playback window") }
            self.window = window
            shell.onQuit = { stop("Trial cancelled") }
            shell.onDisconnect = shell.onQuit
            shell.onShowDiagnostics = { stop("Overlay changed during trial") }
            shell.showHome("Preparing offline playback…", paired: false, busy: true)
            NotificationCenter.default.addObserver(self, selector: #selector(enteredFullscreen),
                name: NSWindow.didEnterFullScreenNotification, object: window)
            NotificationCenter.default.addObserver(self, selector: #selector(leavingFullscreen),
                name: NSWindow.willExitFullScreenNotification, object: window)
            shell.show()
            DispatchQueue.main.async { [self] in enterWhenActive() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [self] in
                if extent == .zero {
                    stop("Fullscreen not ready. Active \(NSApp.isActive), visible \(shell.expectsPresentation), fullscreen \(window.styleMask.contains(.fullScreen))")
                }
            }
        } else {
            let view = borderlessView()
            window.orderFrontRegardless()
            startWhenVisible(view)
        }
    }

    private func startWhenVisible(_ view: NSView, attempts: Int = 100) {
        guard window.occlusionState.contains(.visible) else {
            guard attempts > 0 else { stop("Passive window did not become visible") }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [self] in
                startWhenVisible(view, attempts: attempts - 1)
            }
            return
        }
        start(view: view)
    }

    private func enterWhenActive() {
        guard NSApp.isActive, window.isKeyWindow, window.occlusionState.contains(.visible) else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [self] in enterWhenActive() }
            return
        }
        shell?.showVideo(fullscreen: true)
    }

    @objc private func enteredFullscreen(_ notification: Notification) {
        // Run after the delegate has cleared the transition flag and AppKit
        // has updated the backing size. The warmup starts only after this.
        DispatchQueue.main.async { [self] in startWhenVisible() }
    }

    private func startWhenVisible() {
        guard let shell, extent == .zero else { return }
        // Space activation and the first occlusion notification can follow
        // didEnterFullScreen. The launch timeout still bounds this wait.
        guard shell.expectsPresentation, NSApp.isActive, window.styleMask.contains(.fullScreen) else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [self] in startWhenVisible() }
            return
        }
        shell.labSurface.layoutSubtreeIfNeeded()
        start(view: shell.labSurface)
    }

    @objc private func screenChanged() { headroom() }

    @objc private func leavingFullscreen(_ notification: Notification) {
        if !returningToDesktop { stop("Exited fullscreen during trial") }
    }

    @objc private func returnedToDesktop(_ notification: Notification) {
        DispatchQueue.main.async { exit(0) }
    }

    private func borderlessView() -> NSView {
        guard let screen = NSScreen.main else { stop("Display unavailable") }
        window = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        window.backgroundColor = .black
        let container = window.contentView!
        let view: NSView
        if badgeLayout {
            // Mirror the live surface hierarchy during a measurement. No
            // controls, network activity, camera, or actual stream data.
            container.wantsLayer = true
            view = NSView(frame: container.bounds)
            view.autoresizingMask = [.width, .height]
            container.addSubview(view)
            let label = NSTextField(labelWithString: "   Offline · 00 s   ")
            label.wantsLayer = true
            label.layer?.zPosition = 1
            label.layer?.cornerRadius = 8
            label.layer?.masksToBounds = true
            label.font = .monospacedDigitSystemFont(ofSize: 16, weight: .semibold)
            label.textColor = .white
            label.backgroundColor = NSColor(srgbRed: 0.04, green: 0.23, blue: 0.53, alpha: 0.97)
            label.drawsBackground = true
            label.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(label)
            NSLayoutConstraint.activate([
                label.centerXAnchor.constraint(equalTo: container.centerXAnchor),
                label.bottomAnchor.constraint(equalTo: container.safeAreaLayoutGuide.bottomAnchor, constant: -28)
            ])
            badge = label
        } else {
            view = container
        }
        view.layer = layer
        view.wantsLayer = true
        layer.contentsScale = window.backingScaleFactor
        layer.drawableSize = view.convertToBacking(view.bounds).integral.size
        return view
    }

    private func start(view: NSView) {
        extent = layer.drawableSize
        guard setup.accepts(extent), let trial else { stop("Expected a 3024×1701 active image") }
        let n = bench ? trial.profile.measuredCount : 120
        let delivery = Delivery(warmup: warmup, count: n, profile: trial.profile)
        let measure: Measure = { event, sequence, arrival, _ in delivery.record(event, sequence, arrival) }
        do {
            player = try Replay(url: URL(fileURLWithPath: args[4]))
            guard player.count == 120 else { stop("Expected the generated fixture") }
            let renderer = try Renderer(layer: layer, measure: measure, failure: { _, message in stop(message) })
            renderer.reset(generation: 1)
            headroom = { [weak self] in
                guard let self else { return }
                self.lastHeadroom = Float(self.window.screen?.maximumExtendedDynamicRangeColorComponentValue ?? 0)
                renderer.setHeadroom(self.lastHeadroom)
            }
            headroom()
            NotificationCenter.default.addObserver(self, selector: #selector(screenChanged),
                name: NSApplication.didChangeScreenParametersNotification, object: nil)
            if let candidate = Challenger(rawValue: args[2]), let device = layer.device {
                renderer.labUpscale = try candidate.make(device)
            }
            if trial.schedule.doubleBuffered { layer.maximumDrawableCount = 2 }
            layer.displaySyncEnabled = trial.schedule.displaySync
            if verifyHandoff {
                guard !bench, trial.schedule == .arrival else { stop("Handoff injection requires verify arrival") }
                renderer.labHoldDrawableAt = UInt64(warmup + 30)
            }
            renderer.labSplit = trial.schedule.early
            renderer.labKeepFresh = trial.schedule == .fresh
            if trial.schedule == .holdSmall, let hold = trial.minimumMS {
                renderer.labMinimumDurationFor = { delivery.hold($0) ? hold / 1000 : nil }
            } else {
                renderer.labMinimumDuration = trial.minimumMS.map { $0 / 1000 }
            }
            renderer.labDiscardedGPU = { delivery.discard($0, $1) }
            if let delay = trial.targetDelayMS {
                renderer.labPresentationTime = trial.schedule == .sourceTimed
                    ? { delivery.sourceTarget($0, delayMS: delay, now: CACurrentMediaTime()) }
                    : { delivery.target($0, delayMS: delay, now: CACurrentMediaTime()) }
            }
            let source = Feed(renderer, delivery, onTick: trial.schedule == .link)
            feed = source
            if trial.schedule.requestsLink {
                let display = view.displayLink(target: self, selector: #selector(onDisplay(_:)))
                display.preferredFrameRateRange = CAFrameRateRange(minimum: trial.schedule.minimumHz,
                                                                  maximum: 120, preferred: 120)
                display.add(to: .main, forMode: .common)
                link = display
            }
            let decoder = VideoDecoder(generation: 1, measure: measure, output: { source.offer($0) },
                                       failure: { stop($0) })
            let input = DecoderInput(decoder, count: warmup + n, profile: trial.profile) {
                delivery.admit(index: $0, bytes: $1, keyframe: $2)
            }
            var options: ProcessInfo.ActivityOptions = [.userInitiated, .idleDisplaySleepDisabled]
            if setup.latencyCritical { options.insert(.latencyCritical) }
            activity = ProcessInfo.processInfo.beginActivity(options: options, reason: "Offline presentation experiment")
            let timeout = 15 + Double(warmup + n) * trial.profile.period
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { stop("Presentation timeout") }
            renderer.prepare(mode) { [self] in
                MainActor.assumeIsolated {
                    self.observedWindow = true
                    NotificationCenter.default.addObserver(self, selector: #selector(self.windowChanged(_:)),
                        name: NSWindow.didChangeOcclusionStateNotification, object: self.window)
                    if setup.fullscreen {
                        NotificationCenter.default.addObserver(self, selector: #selector(windowChanged(_:)),
                            name: NSApplication.didResignActiveNotification, object: NSApp)
                    }
                    self.sample()
                    input.start(self.player) {
                        DispatchQueue.main.async { self.finish() }
                    }
                }
            }
        } catch { stop("Display setup failed \(error)") }
    }

    @objc private func windowChanged(_ notification: Notification) { checkWindow() }

    private func checkWindow() {
        guard observedWindow else { return }
        guard window.occlusionState.contains(.visible) else { stop("Window obscured during trial") }
        guard layer.drawableSize == extent else { stop("Drawable resized during trial") }
        if setup.fullscreen && (!NSApp.isActive || shell?.expectsPresentation != true || !window.styleMask.contains(.fullScreen)) {
            stop("Inactive fullscreen playback window")
        }
    }

    @objc func onDisplay(_ sender: CADisplayLink) {
        ticks.append((CACurrentMediaTime(), sender.targetTimestamp - sender.timestamp))
        if trial.schedule == .link { feed.tick() }
    }

    func sample() {
        checkWindow()
        headroom()
        if badgeLayout {
            let label = String(format: "Offline · %02d s", samples.count)
            shell?.trialBadge(label)
            badge?.stringValue = "   " + label + "   "
        }
        // A pointer that moves over the video can change how the system presents it.
        let pointer = NSEvent.mouseLocation
        samples.append(Load(headroom: lastHeadroom, pointerMoved: lastPointer.map { $0 != pointer } ?? false))
        lastPointer = pointer
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.sample() }
    }

    struct Result: Encodable {
        let mode, schedule, profile: String
        let targetDelayMS, minimumMS: Double?
        let counts: Delivery.Report
        let badgeLayout, fullscreen, latencyCritical: Bool
        let drawableWidth, drawableHeight: Int
        let callbacks, drawableCount: Int
        let displaySync: Bool
        let systemToneMap: Bool
        let headroom: Float
        let nominalRefreshHz: Double?
        /// The display's reported update step and refresh limits. Not a measurement of what it did.
        let displayStepMS, minimumRefreshMS, maximumRefreshMS: Double?
        let linkPeriodMS: Timing.Summary
        let samples: [Load]
    }

    func finish() {
        guard let report = feed.delivery.report() else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { self.finish() }
            return
        }
        link?.invalidate()
        guard report.targeted == (trial.schedule.timed ? report.presented + report.skipped : 0)
        else { stop("Target accounting mismatch") }
        checkWindow()
        if verifyHandoff {
            guard feed.delivery.completedHandoff(after: warmup + 30) else { stop("Missing injected drawable handoff") }
            print("Verified handoff to a newer displayed frame without reacquiring the drawable.")
        }
        if bench {
            let span = report.firstArrival...report.lastArrival
            let activeTicks = ticks.filter { span.contains($0.time) }
            var linkPeriod = Timing()
            for tick in activeTicks { linkPeriod.add(tick.period * 1000) }
            guard !trial.schedule.requestsLink || linkPeriod.count > 0 else { stop("Display link inactive") }
            guard !trial.schedule.doubleBuffered || layer.maximumDrawableCount == 2 else { stop("Drawable limit changed") }
            guard layer.displaySyncEnabled == trial.schedule.displaySync else { stop("Display sync changed") }
            // Do not change the system display mode. A nominal rate, sometimes
            // zero, does not establish the spacing of actual presentations.
            let display = window.screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            let rate = display.flatMap { CGDisplayCopyDisplayMode($0.uint32Value)?.refreshRate }
            let result = Result(mode: args[2], schedule: args[3], profile: trial.profile.rawValue,
                                targetDelayMS: trial.targetDelayMS, minimumMS: trial.minimumMS, counts: report,
                                badgeLayout: badgeLayout, fullscreen: setup.fullscreen, latencyCritical: setup.latencyCritical,
                                drawableWidth: Int(extent.width), drawableHeight: Int(extent.height),
                                callbacks: activeTicks.count, drawableCount: layer.maximumDrawableCount,
                                displaySync: layer.displaySyncEnabled,
                                systemToneMap: setup.systemToneMap, headroom: lastHeadroom,
                                nominalRefreshHz: rate,
                                displayStepMS: window.screen.map { 1000 * $0.displayUpdateGranularity },
                                minimumRefreshMS: window.screen.map { 1000 * $0.minimumRefreshInterval },
                                maximumRefreshMS: window.screen.map { 1000 * $0.maximumRefreshInterval },
                                linkPeriodMS: linkPeriod.summary,
                                samples: samples.filter { span.contains($0.seconds) })
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            guard let data = try? encoder.encode(result) else { stop("Encoding failed") }
            if let recordPath {
                // Times and sizes only, written after the last presentation callback.
                do { try feed.delivery.record().write(toFile: recordPath, atomically: true, encoding: .utf8) }
                catch { stop("Could not write the picture record") }
            }
            print(String(decoding: data, as: UTF8.self))
        } else {
            print("Verified \(args[2]) \(args[3]) \(trial.profile.rawValue) callback accounting on a \(Int(extent.width))×\(Int(extent.height)) drawable, fullscreen \(setup.fullscreen).")
        }
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        guard setup.fullscreen, let shell else { exit(0) }
        // Complete the Space transition before the next independent process
        // attempts to enter fullscreen. No sample spans this teardown.
        observedWindow = false
        returningToDesktop = true
        NotificationCenter.default.addObserver(self, selector: #selector(returnedToDesktop),
            name: NSWindow.didExitFullScreenNotification, object: window)
        shell.showHome("Offline playback complete.", paired: false, busy: false)
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { stop("Fullscreen exit timed out") }
    }
}

if CommandLine.arguments.dropFirst() == ["test"] {
    Trial.verify()
    Delivery.verifyAccounting()
    SpacingChecks.verify()
    print("Verified presentation schedules, input profiles and frame accounting.")
    exit(0)
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    guard let setup = DisplaySetup(ProcessInfo.processInfo.environment) else { stop("Invalid lab display settings") }
    app.setActivationPolicy(setup.fullscreen ? .regular : .accessory)
    let trial = DisplayTrial(setup)
    app.delegate = trial
    withExtendedLifetime(trial) { app.run() }
}
