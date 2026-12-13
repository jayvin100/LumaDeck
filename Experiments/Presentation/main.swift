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
    private let queue = DispatchQueue(label: "LumaDeck.Presentation.Input", qos: .userInteractive)

    init(_ decoder: VideoDecoder, count: Int, profile: Profile) {
        self.decoder = decoder
        self.count = count
        self.profile = profile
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
                guard player.withUnit(at: index, { decoder.push($0, arrival: CACurrentMediaTime()) })
                else { stop("Decoder stopped during replay") }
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

    init() {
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
    var player: Replay!
    var trial: Trial!
    let args = CommandLine.arguments
    let warmup = 120, count = 600
    var bench: Bool { args[1] == "bench" }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let trial = Trial(args), args[1] == "verify" || (bench && ProcessInfo.processInfo.environment["LUMADECK_BENCHMARK"] == "1"),
              let mode = Quality(rawValue: Challenger(rawValue: args[2]) == nil ? args[2] : "Direct") else { stop("Use run.sh with a supported mode") }
        self.trial = trial
        Trial.verify()
        Delivery.verifyAccounting()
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
        guard layer.drawableSize == CGSize(width: 3024, height: 1964) else {
            stop("Expected the built-in 3024×1964 backing extent")
        }
        let n = bench ? count : 120
        let delivery = Delivery(warmup: warmup, count: n, profile: trial.profile)
        let measure: Measure = { event, sequence, arrival, _ in delivery.record(event, sequence, arrival) }
        do {
            player = try Replay(url: URL(fileURLWithPath: args[4]))
            guard player.count == 120 else { stop("Expected the generated fixture") }
            let renderer = try Renderer(layer: layer, measure: measure, failure: { _, message in stop(message) })
            renderer.reset(generation: 1)
            if let candidate = Challenger(rawValue: args[2]), let device = layer.device {
                renderer.labUpscale = try candidate.make(device)
            }
            if trial.schedule.doubleBuffered { layer.maximumDrawableCount = 2 }
            renderer.labSplit = trial.schedule.early
            renderer.labKeepFresh = trial.schedule == .fresh
            renderer.labMinimumDuration = trial.minimumMS.map { $0 / 1000 }
            renderer.labDiscardedGPU = { delivery.discard($0, $1) }
            if let delay = trial.targetDelayMS {
                renderer.labPresentationTime = { delivery.target($0, delayMS: delay, now: CACurrentMediaTime()) }
            }
            let source = Feed(renderer, delivery, onTick: trial.schedule == .link)
            feed = source
            if trial.schedule.requestsLink {
                let display = view.displayLink(target: self, selector: #selector(onDisplay(_:)))
                display.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
                display.add(to: .main, forMode: .common)
                link = display
            }
            let decoder = VideoDecoder(generation: 1, measure: measure, output: { source.offer($0) },
                                       failure: { stop($0) })
            let input = DecoderInput(decoder, count: warmup + n, profile: trial.profile)
            window.orderFrontRegardless()
            activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleDisplaySleepDisabled, .latencyCritical],
                                                            reason: "Offline presentation experiment")
            DispatchQueue.main.asyncAfter(deadline: .now() + 25) { stop("Presentation timeout") }
            renderer.prepare(mode) { [self] in
                MainActor.assumeIsolated {
                    self.observedWindow = true
                    NotificationCenter.default.addObserver(self, selector: #selector(self.checkWindow),
                        name: NSWindow.didChangeOcclusionStateNotification, object: self.window)
                    self.sample()
                    input.start(self.player) {
                        DispatchQueue.main.async { self.finish() }
                    }
                }
            }
        } catch { stop("Display setup failed \(error)") }
    }

    @objc func checkWindow() {
        if observedWindow && !window.occlusionState.contains(.visible) { stop("Window obscured") }
    }

    @objc func onDisplay(_ sender: CADisplayLink) {
        ticks.append((CACurrentMediaTime(), sender.targetTimestamp - sender.timestamp))
        if trial.schedule == .link { feed.tick() }
    }

    func sample() {
        badge?.stringValue = String(format: "   Offline · %02d s   ", samples.count)
        samples.append(Load())
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.sample() }
    }

    struct Result: Encodable {
        let mode, schedule, profile: String
        let targetDelayMS, minimumMS: Double?
        let counts: Delivery.Report
        let badgeLayout: Bool
        let callbacks, drawableCount: Int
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
        guard layer.drawableSize == CGSize(width: 3024, height: 1964),
              window.occlusionState.contains(.visible) else { stop("Window hidden or resized") }
        if bench {
            let span = report.firstArrival...report.lastArrival
            let activeTicks = ticks.filter { span.contains($0.time) }
            var linkPeriod = Timing()
            for tick in activeTicks { linkPeriod.add(tick.period * 1000) }
            guard !trial.schedule.requestsLink || linkPeriod.count > 0 else { stop("Display link inactive") }
            guard !trial.schedule.doubleBuffered || layer.maximumDrawableCount == 2 else { stop("Drawable limit changed") }
            let result = Result(mode: args[2], schedule: args[3], profile: trial.profile.rawValue,
                                targetDelayMS: trial.targetDelayMS, minimumMS: trial.minimumMS, counts: report,
                                badgeLayout: badgeLayout, callbacks: activeTicks.count, drawableCount: layer.maximumDrawableCount,
                                linkPeriodMS: linkPeriod.summary,
                                samples: samples.filter { span.contains($0.seconds) })
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            guard let data = try? encoder.encode(result) else { stop("Encoding failed") }
            print(String(decoding: data, as: UTF8.self))
        } else {
            print("Verified \(args[2]) \(args[3]) \(trial.profile.rawValue) callback accounting on a 3024×1964 drawable.")
        }
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        exit(0)
    }
}

if CommandLine.arguments.dropFirst() == ["test"] {
    Trial.verify()
    Delivery.verifyAccounting()
    print("Verified presentation schedules, input profiles and frame accounting.")
    exit(0)
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let trial = DisplayTrial()
    app.delegate = trial
    withExtendedLifetime(trial) { app.run() }
}
