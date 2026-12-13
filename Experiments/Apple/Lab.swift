import CoreML
import Foundation
import Metal
import MetalFX
import VideoToolbox

struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

func check(_ condition: Bool, _ message: String) throws {
    if !condition { throw Failure(message) }
}

func label(_ device: MLComputeDevice?) -> String {
    switch device {
    case .cpu: "CPU"
    case .gpu: "GPU"
    case .neuralEngine: "ANE"
    default: "unknown"
    }
}

func probe() throws {
    print("Core ML devices:", MLModel.availableComputeDevices.map(label).sorted())
    guard let gpu = MTLCreateSystemDefaultDevice() else { throw Failure("No GPU") }
    print("MetalFX Spatial \(gpu.name):", MTLFXSpatialScalerDescriptor.supportsDevice(gpu),
          "Metal 4:", MTLFXSpatialScalerDescriptor.supportsMetal4FX(gpu))
    typealias SR = VTLowLatencySuperResolutionScalerConfiguration
    print("Low-latency SR support:", SR.isSupported)
    guard SR.isSupported else { return }
    if #available(macOS 27, *) {
        for factor in SR.supportedScaleFactors {
            print("  \(factor)x max dimension:", SR.maximumDimension(forSpatialScaleFactor: factor) ?? 0,
                  "max pixels:", SR.maximumPixelCount(forSpatialScaleFactor: factor) ?? 0)
        }
    }
    for (width, height) in [(1920, 1080), (1280, 720), (960, 540), (480, 270)] {
        let factors = SR.supportedScaleFactors(frameWidth: width, frameHeight: height)
        print("  \(width)x\(height) factors:", factors)
        for factor in factors {
            let cfg = SR(frameWidth: width, frameHeight: height, scaleFactor: factor)
            let formats = cfg.supportedPixelFormats.map { code in
                withUnsafeBytes(of: code.bigEndian) { String(decoding: $0, as: UTF8.self) }
            }
            print("    \(factor)x source:", formats, "Main10 x420 candidate:", formats.contains("x420"))
            print("    source requirements:", cfg.sourcePixelBufferAttributes)
            print("    destination requirements:", cfg.destinationPixelBufferAttributes)
        }
    }
}

// Isolated microbenchmarks only. Timing is opt-in even if the binary runs directly.
func sample(_ measurement: String, _ work: () throws -> Double) throws {
    try check(ProcessInfo.processInfo.environment["LUMADECK_BENCHMARK"] == "1",
              "Confirm idle and serialized operation before enabling benchmarks")
    var samples = [Double]()
    for i in -12..<120 {
        let seconds = try autoreleasepool(invoking: work)
        try check(seconds.isFinite && seconds > 0, "No usable timestamps")
        if i >= 0 { samples.append(seconds * 1000) }
    }
    let ordered = samples.sorted()
    func quantile(_ q: Double) -> Double { ordered[Int(ceil(q * Double(samples.count))) - 1] }
    let mean = samples.reduce(0, +) / Double(samples.count)
    let variance = samples.reduce(0.0) { $0 + pow($1 - mean, 2) } / Double(samples.count - 1)
    print(measurement, "ms n=\(samples.count)",
          "p50=\(quantile(0.5)) p90=\(quantile(0.90)) p95=\(quantile(0.95))",
          "p99=\(quantile(0.99)) sample_variance_ms2=\(variance)")
    print("raw_ms", samples.map { String($0) }.joined(separator: ","))
}

@main enum Lab {
    static func main() async {
        do {
            let args = Array(CommandLine.arguments.dropFirst())
            switch args.first {
            case "probe": try probe()
            case "fx", "bench-fx": try metalFX(benchmark: args.first == "bench-fx")
            case "verify", "plan", "bench-ml":
                try check(args.count == 4, "Expected mode, compiled model, compute units and output path")
                try await coreML(mode: args[0], modelURL: URL(fileURLWithPath: args[1]), units: args[2],
                                 output: URL(fileURLWithPath: args[3]))
            default: throw Failure("Use Experiments/Apple/run.sh")
            }
        } catch {
            FileHandle.standardError.write(Data("Apple lab: \(error)\n".utf8))
            exit(1)
        }
    }
}
