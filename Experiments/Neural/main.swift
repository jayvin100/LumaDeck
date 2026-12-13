// Offline companion to the production NeuralScaler. Only this executable
// synchronously drains the command queue and reads results back to the CPU.
import Foundation
import Metal

extension Bundle {
    static var module: Bundle { .main }
}

enum ProbeError: Error {
    case unavailable, missingResource, commandFailed, noTimestamp, invalidArguments
}

func makeSource(_ device: MTLDevice, width: Int, height: Int, pattern: String) throws -> MTLTexture {
    let isByte = pattern == "flat8"
    let desc = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: isByte ? .r8Unorm : .r16Unorm, width: width, height: height, mipmapped: false)
    desc.storageMode = .shared
    desc.usage = .shaderRead
    guard let input = device.makeTexture(descriptor: desc) else { throw ProbeError.missingResource }
    let region = MTLRegionMake2D(0, 0, width, height)
    if isByte {
        let pixels = [UInt8](repeating: 127, count: width * height)
        input.replace(region: region, mipmapLevel: 0, withBytes: pixels, bytesPerRow: width)
    } else {
        var pixels = [UInt16]()
        pixels.reserveCapacity(width * height)
        for y in 0..<height {
            for x in 0..<width {
                let code: Int
                switch pattern {
                case "ramp": code = 64 + x * 876 / (width - 1)
                case "impulse": code = (x == 0 && y == 0) || (x == width / 2 && y == height / 2) ? 940 : 64
                case "checker": code = (x + y) % 2 == 0 ? 940 : 64
                default: code = 64 + (53*x + 13*y + 7*x*y) % 877
                }
                pixels.append(UInt16(code << 6))
            }
        }
        input.replace(region: region, mipmapLevel: 0, withBytes: pixels, bytesPerRow: width * 2)
    }
    return input
}

func verify(_ queue: MTLCommandQueue, scaler: NeuralScaler, directory: URL, label: String) throws {
    for pattern in ["texture", "ramp", "impulse", "checker", "flat8"] {
        let source = try makeSource(queue.device, width: 19, height: 13, pattern: pattern)
        guard let command = queue.makeCommandBuffer() else { throw ProbeError.missingResource }
        let result = try scaler.encode(source, into: command)
        let stride = 256
        guard let bytes = queue.device.makeBuffer(length: stride * result.height, options: .storageModeShared),
              let blit = command.makeBlitCommandEncoder() else { throw ProbeError.missingResource }
        let size = MTLSize(width: result.width, height: result.height, depth: 1)
        blit.copy(from: result, sourceSlice: 0, sourceLevel: 0, sourceOrigin: .init(),
                  sourceSize: size, to: bytes, destinationOffset: 0,
                  destinationBytesPerRow: stride, destinationBytesPerImage: stride * result.height)
        blit.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        guard command.status == .completed else { throw command.error ?? ProbeError.commandFailed }
        var data = Data()
        for y in 0..<result.height {
            data.append(bytes.contents().advanced(by: y * stride).assumingMemoryBound(to: UInt8.self),
                        count: result.width * 2)
        }
        try data.write(to: directory.appendingPathComponent("\(label)-\(pattern).f16"))
    }
}

func bench(_ queue: MTLCommandQueue, scaler: NeuralScaler, label: String) throws {
    guard ProcessInfo.processInfo.environment["LUMADECK_BENCHMARK"] == "1" else {
        throw ProbeError.invalidArguments
    }
    let input = try makeSource(queue.device, width: 1920, height: 1080, pattern: "texture")
    for run in 1...3 {
        var samples = [Double]()
        for frame in -12..<120 {
            let ms: Double = try autoreleasepool {
                guard let command = queue.makeCommandBuffer() else { throw ProbeError.missingResource }
                _ = try scaler.encode(input, into: command)
                command.commit()
                command.waitUntilCompleted()
                guard command.status == .completed else { throw command.error ?? ProbeError.commandFailed }
                guard command.gpuEndTime > command.gpuStartTime, command.gpuStartTime > 0 else {
                    throw ProbeError.noTimestamp
                }
                return 1000.0 * (command.gpuEndTime - command.gpuStartTime)
            }
            if frame >= 0 { samples.append(ms) }
        }
        samples.sort()
        let mean = samples.reduce(0, +) / Double(samples.count)
        let variance = samples.reduce(0.0) { $0 + ($1 - mean) * ($1 - mean) } / Double(samples.count)
        func percentile(_ n: Int) -> Double { samples[(samples.count * n + 99) / 100 - 1] }
        let values = [percentile(50), percentile(90), percentile(95), percentile(99), variance]
        print("lumaOnly \(queue.device.name) \(label) run=\(run) n=\(samples.count)",
              "p50/p90/p95/p99(ms) variance(ms²)", values.map { String(format: "%.4f", $0) }.joined(separator: " "))
    }
}

func run() throws {
    let argv = CommandLine.arguments
    guard argv.count == 5, let channels = Int(argv[2]) else { throw ProbeError.invalidArguments }
    guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
        throw ProbeError.unavailable
    }
    let scaler = try NeuralScaler(device: device, channels: channels)
    switch argv[1] {
    case "verify": try verify(queue, scaler: scaler, directory: URL(fileURLWithPath: argv[4]), label: argv[3])
    case "bench": try bench(queue, scaler: scaler, label: argv[3])
    default: throw ProbeError.invalidArguments
    }
}

do {
    try run()
} catch {
    FileHandle.standardError.write(Data("Neural probe failed: \(error)\n".utf8))
    exit(1)
}
