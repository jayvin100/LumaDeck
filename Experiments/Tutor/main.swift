import Foundation
import Metal

extension Bundle { static var module: Bundle { .main } }

let root = URL(fileURLWithPath: ".build/tutor")
guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
    fatalError("Metal unavailable")
}
let model = try NeuralScaler(device: device, channels: 16)
let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r16Unorm, width: 256, height: 144, mipmapped: false)
desc.usage = .shaderRead
desc.storageMode = .shared
let length = 512 * 288 * 2
guard let source = device.makeTexture(descriptor: desc),
      let buffer = device.makeBuffer(length: length, options: .storageModeShared) else {
    fatalError("Tutor allocation failed")
}

for index in 0..<24 {
    let slug = root.appendingPathComponent(String(format: "%03d", index))
    let bytes = try Data(contentsOf: slug.appendingPathExtension("p010"))
    precondition(bytes.count == 256 * 144 * 2)
    bytes.withUnsafeBytes {
        source.replace(region: MTLRegionMake2D(0, 0, 256, 144), mipmapLevel: 0,
                       withBytes: $0.baseAddress!, bytesPerRow: 512)
    }
    guard let command = queue.makeCommandBuffer() else { fatalError("No teacher command") }
    let y = try model.encode(source, into: command)
    guard let blit = command.makeBlitCommandEncoder() else { fatalError("Missing blit") }
    blit.copy(from: y, sourceSlice: 0, sourceLevel: 0, sourceOrigin: .init(),
              sourceSize: MTLSize(width: 512, height: 288, depth: 1),
              to: buffer, destinationOffset: 0, destinationBytesPerRow: 1024, destinationBytesPerImage: length)
    blit.endEncoding()
    command.commit()
    command.waitUntilCompleted()
    guard command.status == .completed else { fatalError("Teacher evaluation failed") }
    let values = buffer.contents().assumingMemoryBound(to: Float16.self)
    precondition((0..<length / 2).allSatisfy { values[$0].isFinite })
    try Data(bytes: buffer.contents(), count: length).write(to: slug.appendingPathExtension("x2"), options: .atomic)
}
print("Tutor generated 20 training and four held-out 256×144 pairs with 512×288 dense targets.")
