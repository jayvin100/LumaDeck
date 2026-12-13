import Foundation
import QuartzCore

/// A one-shot player for short 60 Hz, low-delay Annex B HEVC fixtures with
/// access unit delimiters (AUD). This intentionally isn't a container demuxer.
final class Replay: @unchecked Sendable {
    private let queue = DispatchQueue(label: "LumaDeck.Replay", qos: .userInitiated)
    private let data: Data
    private let units: [Range<Int>]
    private let cancellation = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var cancelled = false
    var count: Int { units.count }

    init(url: URL) throws {
        let limit = 64 * 1024 * 1024
        let properties = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard properties.isRegularFile == true, let size = properties.fileSize,
              size > 0, size <= limit else { throw ReplayError.size }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        guard let data = try file.read(upToCount: size + 1), data.count == size else {
            throw ReplayError.size
        }
        self.data = data
        units = try data.withUnsafeBytes(Self.index)
    }

    #if LUMADECK_LAB
    /// The presentation lab drives these immutable units from its own clock.
    func withUnit(at index: Int, _ consume: (UnsafeRawBufferPointer) -> Bool) -> Bool {
        let unit = units[index % units.count]
        return data.withUnsafeBytes { consume(UnsafeRawBufferPointer(rebasing: $0[unit])) }
    }
    #endif

    /// A rejected picture ends playback. `ended` runs exactly once on the
    /// same queue after the last borrowed buffer is released, even on cancel.
    func play(loop: Bool, submit: @escaping @Sendable (UnsafeRawBufferPointer, Double) -> Bool,
              ended: @escaping @Sendable () -> Void) {
        queue.async { [self] in
            defer { ended() }
            var deadline = DispatchTime.now()
            repeat {
                for unit in units {
                    if cancellation.wait(timeout: deadline) == .success ||
                        lock.withLock({ cancelled }) { return }
                    let now = DispatchTime.now()
                    // Keep a stable phase through timer jitter. A stall starts a
                    // new phase instead of compressing the next few intervals.
                    if now > deadline + .milliseconds(1) { deadline = now }
                    deadline = deadline + .nanoseconds(16_666_667)
                    guard data.withUnsafeBytes({ raw in
                        submit(UnsafeRawBufferPointer(rebasing: raw[unit]), CACurrentMediaTime())
                    }) else { return }
                }
            } while loop
        }
    }

    /// Nonblocking. The owner must wait for ended before draining its decoder.
    func cancel() {
        lock.withLock { cancelled = true }
        cancellation.signal()
    }

    private static func index(_ bytes: UnsafeRawBufferPointer) throws -> [Range<Int>] {
        var result: [Range<Int>] = []
        var start = 0
        var zeros = 0
        var sawPrefix = false
        var sawAUD = false
        var sawPicture = false
        var parameterSets = Set<UInt8>()

        for i in bytes.indices {
            let byte = bytes[i]
            if byte == 0 { zeros += 1; continue }
            defer { zeros = 0 }
            guard byte == 1, zeros >= 2 else {
                guard sawPrefix else { throw ReplayError.format }
                continue
            }
            sawPrefix = true
            guard i + 3 < bytes.count, bytes[i + 1] & 0x80 == 0,
                  bytes[i + 2] & 7 != 0 else { throw ReplayError.format }
            let type = (bytes[i + 1] >> 1) & 63
            if type == 35 {
                if sawAUD {
                    let end = i - zeros
                    guard sawPicture else { throw ReplayError.format }
                    guard result.count < 18_000, end - start <= 16 * 1024 * 1024 else {
                        throw ReplayError.size
                    }
                    result.append(start..<end)
                    start = end
                }
                sawAUD = true
                sawPicture = false
            } else if (32...34).contains(type) {
                parameterSets.insert(type)
            } else if type < 32 {
                let firstSlice = bytes[i + 3] & 0x80 != 0
                guard sawAUD, firstSlice != sawPicture, parameterSets.count == 3,
                      !result.isEmpty || (16...21).contains(type) else { throw ReplayError.format }
                sawPicture = true
            }
        }
        guard sawPicture else { throw ReplayError.format }
        guard result.count < 18_000, bytes.count - start <= 16 * 1024 * 1024 else {
            throw ReplayError.size
        }
        result.append(start..<bytes.count)
        return result
    }

    private enum ReplayError: LocalizedError {
        case size, format
        var errorDescription: String? {
            switch self {
            case .size: "Use a local HEVC fixture up to 64 MiB, 18,000 frames and 16 MiB per frame."
            case .format: "Expected Annex B HEVC with AUD delimiters, parameter sets and a keyframe."
            }
        }
    }
}
