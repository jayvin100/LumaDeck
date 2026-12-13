import AppKit
import Foundation
import QuartzCore
import IOKit

extension Bundle { static var module: Bundle { .main } }

func stop(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

// Only the serial replay queue calls submit and finish.
final class DecoderInput: @unchecked Sendable {
    private let decoder: VideoDecoder
    private var left: Int
    init(_ decoder: VideoDecoder, count: Int) {
        self.decoder = decoder
        left = count
    }
    func finish() { decoder.finish() }
    func submit(_ bytes: UnsafeRawBufferPointer, at time: Double) -> Bool {
        guard left > 0 else { return false }
        left -= 1
        return decoder.push(bytes, arrival: time)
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
    var ticks: [Double] = []
    var observedWindow = false
    var player: Replay!
    let args = CommandLine.arguments
    let warmup = 120, count = 600
    var bench: Bool { args[1] == "bench" }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard args.count == 5, args[1] == "verify" || (bench && ProcessInfo.processInfo.environment["LUMADECK_BENCHMARK"] == "1"),
              let mode = Quality(rawValue: args[2]), mode != .adaptive,
              ["arrival", "link"].contains(args[3]) else { stop("Use run.sh with a supported mode") }
        Delivery.verifyAccounting()
        guard let screen = NSScreen.main else { stop("Display unavailable") }
        window = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        window.backgroundColor = .black
        let view = window.contentView!
        view.layer = layer
        view.wantsLayer = true
        layer.contentsScale = window.backingScaleFactor
        layer.drawableSize = view.convertToBacking(view.bounds).integral.size
        guard layer.drawableSize == CGSize(width: 3024, height: 1964) else {
            stop("Expected the built-in 3024×1964 backing extent")
        }
        let n = bench ? count : 120
        let delivery = Delivery(warmup: warmup, count: n)
        let measure: Measure = { event, sequence, arrival, _ in delivery.record(event, sequence, arrival) }
        do {
            player = try Replay(url: URL(fileURLWithPath: args[4]))
            guard player.count == 120 else { stop("Expected the generated fixture") }
            let renderer = try Renderer(layer: layer, measure: measure, failure: { stop($0) })
            renderer.reset(generation: 1)
            let source = Feed(renderer, delivery, onTick: args[3] == "link")
            feed = source
            if args[3] == "link" {
                let display = view.displayLink(target: self, selector: #selector(onDisplay(_:)))
                display.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
                display.add(to: .main, forMode: .common)
                link = display
            }
            let decoder = VideoDecoder(generation: 1, measure: measure, output: { source.offer($0) },
                                       failure: { stop($0) })
            let input = DecoderInput(decoder, count: warmup + n)
            window.orderFrontRegardless()
            activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleDisplaySleepDisabled],
                                                            reason: "Offline presentation experiment")
            DispatchQueue.main.asyncAfter(deadline: .now() + 25) { stop("Presentation timeout") }
            renderer.prepare(mode) { [self] in
                MainActor.assumeIsolated {
                    self.observedWindow = true
                    NotificationCenter.default.addObserver(self, selector: #selector(self.checkWindow),
                        name: NSWindow.didChangeOcclusionStateNotification, object: self.window)
                    self.sample()
                    self.player.play(loop: true, submit: { bytes, time in
                        input.submit(bytes, at: time)
                    }, ended: {
                        input.finish()
                        DispatchQueue.main.async { self.finish() }
                    })
                }
            }
        } catch { stop("Display setup failed \(error)") }
    }

    @objc func checkWindow() {
        if observedWindow && !window.occlusionState.contains(.visible) { stop("Window obscured") }
    }

    @objc func onDisplay(_ sender: CADisplayLink) {
        ticks.append(CACurrentMediaTime())
        feed.tick()
    }

    func sample() {
        samples.append(Load())
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.sample() }
    }

    struct Result: Encodable {
        let mode, schedule: String
        let counts: Delivery.Report
        let callbacks: Int
        let samples: [Load]
    }

    func finish() {
        guard let report = feed.delivery.report() else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { self.finish() }
            return
        }
        link?.invalidate()
        guard layer.drawableSize == CGSize(width: 3024, height: 1964),
              window.occlusionState.contains(.visible) else { stop("Window hidden or resized") }
        if bench {
            let span = report.firstArrival...report.lastArrival
            let result = Result(mode: args[2], schedule: args[3], counts: report,
                                callbacks: ticks.filter { span.contains($0) }.count,
                                samples: samples.filter { span.contains($0.seconds) })
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            guard let data = try? encoder.encode(result) else { stop("Encoding failed") }
            print(String(decoding: data, as: UTF8.self))
        } else {
            print("Verified \(args[2]) \(args[3]) callback accounting on a 3024×1964 drawable.")
        }
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        exit(0)
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let trial = DisplayTrial()
    app.delegate = trial
    withExtendedLifetime(trial) { app.run() }
}
