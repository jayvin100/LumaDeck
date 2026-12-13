import CoreML
import Foundation

private func report(_ plan: MLComputePlan) throws {
    var assignments = [String: [String]]()
    switch plan.modelStructure {
    case .neuralNetwork(let network):
        for layer in network.layers {
            let device = label(plan.deviceUsage(for: layer)?.preferred)
            assignments[device, default: []].append(layer.name)
        }
    case .program(let program):
        guard let function = program.functions["main"] else { throw Failure("Missing main function") }
        for operation in function.block.operations where operation.operatorName != "const" {
            let device = label(plan.deviceUsage(for: operation)?.preferred)
            assignments[device, default: []].append(operation.operatorName)
        }
    default: throw Failure("Unexpected Core ML model structure")
    }
    for device in assignments.keys.sorted() {
        print("  Preferred \(device) (estimate only):", assignments[device, default: []].joined(separator: " "))
    }
}

func coreML(mode: String, modelURL: URL, units: String, output: URL) async throws {
    let config = MLModelConfiguration()
    switch units {
    case "cpu": config.computeUnits = .cpuOnly
    case "cpu-gpu": config.computeUnits = .cpuAndGPU
    case "cpu-ane": config.computeUnits = .cpuAndNeuralEngine
    case "all": config.computeUnits = .all
    default: throw Failure("Unknown Core ML setting")
    }
    print("\(modelURL.lastPathComponent) computeUnits=\(units)")
    let plan = try await MLComputePlan.load(contentsOf: modelURL, configuration: config)
    try report(plan)
    if mode == "plan" { return }
    let model = try await MLModel.load(contentsOf: modelURL, configuration: config)
    let (w, h) = mode == "verify" ? (19, 13) : (1920, 1080)
    let input = try MLMultiArray(shape: [1, 1, h as NSNumber, w as NSNumber], dataType: .float16)
    input.withUnsafeMutableBufferPointer(ofType: Float16.self) { values, strides in
        for y in 0..<h {
            for x in 0..<w {
                let value = 64 + (53 * x + 13 * y + 7 * x * y) % 877
                values[y * strides[2] + x * strides[3]] = Float16(value) / 1024
            }
        }
    }
    let features = try MLDictionaryFeatureProvider(dictionary: ["luma": MLFeatureValue(multiArray: input)])
    func predict() throws -> MLMultiArray {
        guard let array = try model.prediction(from: features).featureValue(for: "upscaled")?.multiArrayValue
        else { throw Failure("Missing model output") }
        return array
    }
    let result = try predict()
    try check(result.shape.map(\.intValue) == [1, 1, 2 * h, 2 * w] && result.dataType == .float16,
              "Unexpected output shape or type")
    if mode == "bench-ml" {
        try sample("Core ML prediction wall time, resident Float16 input") {
            let start = DispatchTime.now().uptimeNanoseconds
            _ = try predict()
            return Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9
        }
    } else {
        // Read by coordinate to support noncontiguous output strides.
        var pixels = [Float16]()
        for y in 0..<(2 * h) {
            for x in 0..<(2 * w) {
                let pixel = Float16(result[[0, 0, y as NSNumber, x as NSNumber]].floatValue)
                try check(pixel.isFinite, "Nonfinite Core ML output")
                pixels.append(pixel)
            }
        }
        try pixels.withUnsafeBytes { try Data($0).write(to: output, options: .atomic) }
    }
}
