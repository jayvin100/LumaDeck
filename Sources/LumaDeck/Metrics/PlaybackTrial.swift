import Foundation

/// Manual trials and continuous live sections share one report format. They
/// contain aggregate delivery and hardware counters, never media or inputs.
struct PlaybackTrial {
    struct Counters {
        let bytes, lost, recovered, videoFECFailures: Int
        let receiveWork: MediaHealth.ReceiveWork
        let audio: AudioAccounting.Totals
        let audioArrivalGaps, concealments, decoderMisses, overlappingPauses: Int
        let queued: UInt32
        let cpu: Double?
        let peakResidentBytes: Int64?

        init(_ attempt: Attempt?) {
            let video = attempt?.health.videoTotals()
            bytes = video?.bytes ?? 0
            lost = video?.lost ?? 0
            recovered = video?.recovered ?? 0
            videoFECFailures = video?.fecFailures ?? 0
            let receive = attempt?.health.receiveSnapshot
            receiveWork = receive?.work ?? .init()
            overlappingPauses = receive?.paired ?? 0
            audioArrivalGaps = receive?.audioGaps ?? 0
            concealments = receive?.concealed ?? 0
            decoderMisses = receive?.missed ?? 0
            audio = attempt?.sound.totals ?? .init()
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
        let videoMbps, minSampleMbps, maxSampleMbps: Double?
        let bitrateSamples: Int
        let lost, recovered, videoFECFailures: Int
        let receiveWork: MediaHealth.ReceiveWork?
        let acceptedAudioFrames, audioPulls, postPullQueueFrameSum: UInt64
        let audioGaps, audioDrops, renderedAudioFrames: UInt64
        let audioRejectedFrames, audioPaddingFrames, audioClockJumps: UInt64
        let audioArrivalGapsOver25ms, opusConcealments, opusDecoderMisses, overlappingAVPauses: Int
        let minQueueFrames, maxQueueFrames: UInt32
        let cpuCores: Double?
        let processPeakBytes: Int64?
        let maxThermalState, hiddenTicks: Int

        func save(in directory: URL) throws {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
            try PlaybackTrial.store(encoder.encode(self), live: live, in: directory)
        }
    }

    // One atomic replacement covers the current minute and its four
    // predecessors. Never nest histories or mix in offline replays.
    static func store(_ data: Data, live: Bool, in directory: URL) throws {
        let latest = directory.appendingPathComponent(live ? "LastTrial.json" : "LastReplay.json")
        guard live, FileManager.default.fileExists(atPath: latest.path) else {
            try data.write(to: latest, options: .atomic)
            return
        }
        let properties = try latest.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard properties.isRegularFile == true, properties.isSymbolicLink != true,
              let size = properties.fileSize, size < 256 * 1024 else { throw CocoaError(.fileReadCorruptFile) }
        typealias Object = [String: Any]
        let old = try Data(contentsOf: latest)
        guard var current = try JSONSerialization.jsonObject(with: data) as? Object,
              var prior = try JSONSerialization.jsonObject(with: old) as? Object,
              current["live"] as? Bool == true, prior["live"] as? Bool == true else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let history = prior.removeValue(forKey: "previousTrials") as? [Object] ?? []
        current["previousTrials"] = [prior] + history.filter {
            $0["live"] as? Bool == true && $0["previousTrials"] == nil
        }.prefix(3)
        let bytes = try JSONSerialization.data(withJSONObject: current, options: [.sortedKeys, .prettyPrinted])
        try bytes.write(to: latest, options: .atomic)
    }

    let start: Double
    private let first: Counters
    private let live: Bool
    private var low: UInt32, high: UInt32
    private var thermal = ProcessInfo.processInfo.thermalState.rawValue
    private var hidden = 0
    private var lastRateTime: Double
    private var lastRateBytes: Int
    private var lowRate: Double?, highRate: Double?, rateSamples = 0

    init(now: Double, attempt: Attempt?) {
        self.init(now: now, live: attempt != nil, first: Counters(attempt))
    }

    init(now: Double, live: Bool, first: Counters) {
        start = now
        self.live = live
        self.first = first
        lastRateTime = now
        lastRateBytes = first.bytes
        low = first.queued
        high = first.queued
    }

    mutating func sampleRate(now: Double, bytes: Int) {
        let interval = now - lastRateTime
        guard interval >= 0.5 else { return }
        defer { lastRateTime = now; lastRateBytes = bytes }
        guard interval <= 1.5, now <= start + Telemetry.trialDuration, bytes >= lastRateBytes else { return }
        let mbps = Double(bytes - lastRateBytes) * 8e-6 / interval
        lowRate = min(lowRate ?? mbps, mbps)
        highRate = max(highRate ?? mbps, mbps)
        rateSamples += 1
    }

    mutating func sample(queued: UInt32, visible: Bool) {
        low = min(low, queued)
        high = max(high, queued)
        thermal = max(thermal, ProcessInfo.processInfo.thermalState.rawValue)
        if !visible { hidden += 1 }
    }

    func report(now: Double, attempt: Attempt?, video: Telemetry.Window) -> Report {
        report(now: now, end: Counters(attempt), video: video, duration: Telemetry.trialDuration)
    }

    func report(now: Double, end: Counters, video: Telemetry.Window, duration: Double) -> Report {
        let elapsed = max(now - start, 0.001)
        func delta(_ key: KeyPath<AudioAccounting.Totals, UInt64>) -> UInt64 {
            let value = end.audio[keyPath: key]
            return value - min(value, first.audio[keyPath: key])
        }
        let cores = end.cpu.flatMap { final in first.cpu.map { (final - $0) / elapsed } }
        return Report(build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "development",
                      live: live, settled: video.counts.settled, videoSeconds: duration, counterSeconds: elapsed, video: video,
                      videoMbps: live ? Double(end.bytes - first.bytes) * 8e-6 / elapsed : nil,
                      minSampleMbps: lowRate, maxSampleMbps: highRate, bitrateSamples: rateSamples,
                      lost: end.lost - first.lost, recovered: end.recovered - first.recovered,
                      videoFECFailures: end.videoFECFailures - first.videoFECFailures,
                      receiveWork: live ? end.receiveWork.since(first.receiveWork) : nil,
                      acceptedAudioFrames: delta(\.accepted), audioPulls: delta(\.pulls),
                      postPullQueueFrameSum: delta(\.depthSum),
                      audioGaps: delta(\.gaps), audioDrops: delta(\.dropped), renderedAudioFrames: delta(\.rendered),
                      audioRejectedFrames: delta(\.rejected), audioPaddingFrames: delta(\.padding),
                      audioClockJumps: delta(\.clockJumps),
                      audioArrivalGapsOver25ms: end.audioArrivalGaps - first.audioArrivalGaps,
                      opusConcealments: end.concealments - first.concealments,
                      opusDecoderMisses: end.decoderMisses - first.decoderMisses,
                      overlappingAVPauses: end.overlappingPauses - first.overlappingPauses,
                      minQueueFrames: low, maxQueueFrames: high, cpuCores: cores,
                      processPeakBytes: end.peakResidentBytes, maxThermalState: thermal, hiddenTicks: hidden)
    }
}
