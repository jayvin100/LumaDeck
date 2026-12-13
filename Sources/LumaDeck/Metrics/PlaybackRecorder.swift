import Foundation
import QuartzCore

/// One folder per app launch. Each file is an aggregate interval with no
/// stream payload, credentials, host time, controller events or screenshots.
final class PlaybackArchive: @unchecked Sendable {
    private let queue = DispatchQueue(label: "LumaDeck.playback.reports", qos: .utility)
    private let directory: URL?
    private var next = 1 // serial writer only
    private let lock = NSLock()
    private var written = 0
    private var failures = 0

    init(root: URL? = FileManager.default.urls(for: .applicationSupportDirectory,
                                              in: .userDomainMask).first?.appendingPathComponent("LumaDeck")) {
        directory = root?.appendingPathComponent("PlaybackSessions", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    var status: (saved: Int, failed: Int) { lock.withLock { (written, failures) } }

    func append(_ report: PlaybackTrial.Report) {
        guard report.live else { return }
        queue.async { [self] in
            defer { next += 1 }
            do {
                guard let directory else { throw CocoaError(.fileNoSuchFile) }
                let parent = directory.deletingLastPathComponent()
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
                for folder in [parent, directory] {
                    let info = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                    guard info.isDirectory == true, info.isSymbolicLink != true else {
                        throw CocoaError(.fileWriteNoPermission)
                    }
                }
                let path = directory.appendingPathComponent(String(format: "%06d.json", next))
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys]
                try encoder.encode(report).write(to: path, options: .atomic)
                lock.withLock { written += 1 }
            } catch {
                lock.withLock { failures += 1 }
            }
        }
    }

    /// Only use at termination or in tests. Never wait for disk on a media thread.
    func flush() { queue.sync {} }
}

/// The main actor snapshots sound and network totals once per boundary.
/// Late video callbacks still go to the minute containing their source.
@MainActor
final class PlaybackRecorder {
    private struct Pending {
        let trial: PlaybackTrial
        let until: Double
        let counters: PlaybackTrial.Counters
    }
    private let telemetry: Telemetry
    let archive: PlaybackArchive
    private let clock: () -> Double
    private var current: PlaybackTrial?
    private var pending: Pending?
    private var finalPart: Pending?
    private var nextBoundary = 0.0

    init(telemetry: Telemetry, archive: PlaybackArchive = PlaybackArchive(),
         clock: @escaping () -> Double = CACurrentMediaTime) {
        self.telemetry = telemetry
        self.archive = archive
        self.clock = clock
    }

    var active: Bool { current != nil }
    var menuTitle: String {
        let state = archive.status
        if state.failed > 0 { return "Playback statistics · \(state.failed) failed to save" }
        if active { return "Recording playback statistics · \(state.saved) saved" }
        return state.saved > 0 ? "Playback statistics · \(state.saved) saved" : "Live playback statistics save automatically"
    }

    func start(attempt: Attempt?, launch: Telemetry.LaunchContext? = nil) {
        guard !active, finalPart == nil else { return }
        let start = telemetry.openSection(launch: launch, clock: clock)
        current = PlaybackTrial(now: start, live: true, first: .init(attempt))
        nextBoundary = start + Telemetry.trialDuration
    }

    func tick(attempt: Attempt?, visible: Bool, display: DisplaySample? = nil) {
        guard active else { return }
        let now = clock()
        if let display { telemetry.sampleDisplay(display, at: now) }
        if let pending { drain(force: now - pending.until >= 3) }
        if let attempt { current?.sampleRate(now: now, bytes: attempt.health.videoTotals().bytes) }
        current?.sample(queued: attempt?.sound.queuedFrames ?? 0, visible: visible)
        guard now >= nextBoundary, let old = current else { return }
        drain(force: true)
        let edge = telemetry.openSection(clock: clock)
        let counters = PlaybackTrial.Counters(attempt)
        pending = Pending(trial: old, until: edge, counters: counters)
        current = PlaybackTrial(now: edge, live: true, first: counters)
        nextBoundary += Telemetry.trialDuration
        if nextBoundary <= edge { nextBoundary = edge + Telemetry.trialDuration }
    }

    private func drain(force: Bool) {
        guard let pending, let window = telemetry.drainSection(force: force) else { return }
        self.pending = nil
        save(pending, window: window)
    }

    private func save(_ part: Pending, window: Telemetry.Window) {
        let elapsed = part.until - part.trial.start
        guard elapsed > 0 else { return }
        let report = part.trial.report(now: part.until, end: part.counters, video: window, duration: elapsed)
        // Keep whole silent intervals during interruptions. Ignore an empty
        // sub-second tail when closing exactly at a section boundary.
        if elapsed >= 1 || window.counts.received > 0 || report.renderedAudioFrames > 0 {
            archive.append(report)
        }
    }

    func freeze(attempt: Attempt?) {
        guard let current else { return }
        finalPart = Pending(trial: current, until: telemetry.freezeRecording(clock: clock), counters: .init(attempt))
        self.current = nil
    }

    @discardableResult
    func finish(force: Bool) -> Bool {
        guard let finalPart else { return true }
        guard force || telemetry.recordingSettled else { return false }
        drain(force: true)
        if let window = telemetry.closeSection() { save(finalPart, window: window) }
        self.finalPart = nil
        return true
    }

    func stop(attempt: Attempt?) {
        freeze(attempt: attempt)
        finish(force: true)
    }
}
