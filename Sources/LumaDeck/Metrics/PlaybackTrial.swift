import Foundation

/// Only an explicit menu action starts collection. The single local report
/// contains aggregate delivery and hardware counters, never media or inputs.
struct PlaybackTrial {
    struct Counters {
        let bytes, lost, recovered: Int
        let underruns, dropped, rendered: UInt64
        let queued: UInt32
        let cpu: Double?
        let peakResidentBytes: Int64?

        init(_ attempt: Attempt?) {
            let video = attempt?.health.videoTotals()
            bytes = video?.bytes ?? 0
            lost = video?.lost ?? 0
            recovered = video?.recovered ?? 0
            underruns = attempt?.sound.underruns ?? 0
            dropped = attempt?.sound.droppedFrames ?? 0
            rendered = attempt?.sound.renderedFrames ?? 0
            queued = attempt?.sound.queuedFrames ?? 0
            var usage = rusage()
            if getrusage(RUSAGE_SELF, &usage) == 0 {
                func seconds(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1e6 }
                cpu = seconds(usage.ru_utime) + seconds(usage.ru_stime)
                peakResidentBytes = Int64(usage.ru_maxrss)
            } else {
                cpu = nil
                peakResidentBytes = nil
            }
        }
    }

    struct Report: Encodable {
        let build: String
        let live, settled: Bool
        let videoSeconds, counterSeconds: Double
        let video: Telemetry.Window
        let videoMbps: Double?
        let lost, recovered: Int
        let audioGaps, audioDrops, renderedAudioFrames: UInt64
        let minQueueFrames, maxQueueFrames: UInt32
        let cpuCores: Double?
        let processPeakBytes: Int64?
        let maxThermalState, hiddenTicks: Int

        func save(in directory: URL) throws {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
            let name = live ? "LastTrial.json" : "LastReplay.json"
            try encoder.encode(self).write(to: directory.appendingPathComponent(name), options: .atomic)
        }
    }

    let start: Double
    private let first: Counters
    private let live: Bool
    private var low: UInt32, high: UInt32
    private var thermal = ProcessInfo.processInfo.thermalState.rawValue
    private var hidden = 0

    init(now: Double, attempt: Attempt?) {
        start = now
        live = attempt != nil
        first = Counters(attempt)
        low = first.queued
        high = first.queued
    }

    mutating func sample(queued: UInt32, visible: Bool) {
        low = min(low, queued)
        high = max(high, queued)
        thermal = max(thermal, ProcessInfo.processInfo.thermalState.rawValue)
        if !visible { hidden += 1 }
    }

    func report(now: Double, attempt: Attempt?, video: Telemetry.Window) -> Report {
        let end = Counters(attempt)
        let elapsed = max(now - start, 0.001)
        let cores = end.cpu.flatMap { final in first.cpu.map { (final - $0) / elapsed } }
        return Report(build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "development",
                      live: live, settled: video.counts.settled, videoSeconds: Telemetry.trialDuration, counterSeconds: elapsed, video: video,
                      videoMbps: live ? Double(end.bytes - first.bytes) * 8e-6 / elapsed : nil,
                      lost: end.lost - first.lost, recovered: end.recovered - first.recovered,
                      audioGaps: end.underruns - min(end.underruns, first.underruns),
                      audioDrops: end.dropped - min(end.dropped, first.dropped),
                      renderedAudioFrames: end.rendered - min(end.rendered, first.rendered),
                      minQueueFrames: low, maxQueueFrames: high, cpuCores: cores,
                      processPeakBytes: end.peakResidentBytes, maxThermalState: thermal, hiddenTicks: hidden)
    }
}
