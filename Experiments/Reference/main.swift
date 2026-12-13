import Foundation
import Metal

// Offline only. The single in-flight frame keeps intermediate storage bounded.
let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let count = Int(CommandLine.arguments[2])!
let interval = Int(CommandLine.arguments[3])!
precondition(interval == 1 || interval == 6)
let gpu = MTLCreateSystemDefaultDevice()!
let queue = gpu.makeCommandQueue()!
let options = MTLCompileOptions()
options.mathMode = .safe
options.mathFloatingPointFunctions = .precise
let source = try String(contentsOfFile: "Experiments/Reference/Scene.metal", encoding: .utf8)
let library = try gpu.makeLibrary(source: source, options: options)
func pipeline(_ name: String) throws -> MTLComputePipelineState {
    try gpu.makeComputePipelineState(function: library.makeFunction(name: name)!)
}
let scene = try pipeline("renderScene")
let resize = try pipeline("downsample")
let pack = try pipeline("pack420")
let image = gpu.makeBuffer(length: 3024 * 1701 * 16, options: .storageModePrivate)!
let ycbcr = gpu.makeBuffer(length: 1920 * 1080 * 16, options: .storageModePrivate)!
let rgb = gpu.makeBuffer(length: 3024 * 1701 * 6, options: .storageModeShared)!
let yuv = gpu.makeBuffer(length: 1920 * 1080 * 3, options: .storageModeShared)!

func bytes(_ buffer: MTLBuffer) -> Data {
    Data(bytesNoCopy: buffer.contents(), count: buffer.length, deallocator: .none)
}

for index in 0..<count {
    try autoreleasepool {
        let command = queue.makeCommandBuffer()!
        func dispatch(_ kernel: MTLComputePipelineState, _ width: Int, _ height: Int,
                      _ buffers: [MTLBuffer]) {
            let encoder = command.makeComputeCommandEncoder()!
            encoder.setComputePipelineState(kernel)
            var frame = UInt32(index)
            encoder.setBytes(&frame, length: 4, index: 0)
            for (i, buffer) in buffers.enumerated() {
                encoder.setBuffer(buffer, offset: 0, index: i + 1)
            }
            encoder.dispatchThreads(MTLSize(width: width, height: height, depth: 1),
                                    threadsPerThreadgroup: MTLSize(width: 16, height: 8, depth: 1))
            encoder.endEncoding()
        }
        dispatch(scene, 3024, 1701, [image, rgb])
        dispatch(resize, 1920, 1080, [image, ycbcr])
        dispatch(pack, 960, 540, [ycbcr, yuv])
        command.commit()
        command.waitUntilCompleted()
        if let error = command.error { throw error }
        if index % interval == 0 {
            try bytes(rgb).write(to: folder.appendingPathComponent(String(format: "%03d.rgb", index)))
        }
        try FileHandle.standardOutput.write(contentsOf: bytes(yuv))
    }
}
