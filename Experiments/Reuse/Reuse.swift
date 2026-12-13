import CoreVideo
import Foundation
import Metal

// Standalone experiment only. Never stall the playback queue to read this flag.
enum Failure: Error { case invalid(String) }

func check(_ condition: Bool, _ detail: String) throws {
    if !condition { throw Failure.invalid(detail) }
}

// The caller supplies resolved state external to CVPixelBuffer. Increment the
// revisions on *every* rendering change, even when the display ID is unchanged.
struct Context: Equatable {
    var generation: UInt64 = 1
    var formatRevision: UInt64 = 1     // format description, fallback color and HDR metadata
    var crop = CGRect(x: 0, y: 0, width: 1, height: 1)
    var drawablePixels = CGSize(width: 3024, height: 1964)
    var videoPixels = CGRect(x: 0, y: 131, width: 3024, height: 1701)
    var displayID: UInt32 = 1
    var displayRevision: UInt64 = 1    // profile, scale, color space, EDR and headroom
    var settingsRevision: UInt64 = 1   // model, precision, sampling, tone mapping, etc.
}

struct Key: Equatable {
    let context: Context
    let format: OSType
    let width, height: Int
    let propagated, local: NSDictionary?

    init(_ buffer: CVPixelBuffer, _ context: Context) {
        self.context = context
        format = CVPixelBufferGetPixelFormatType(buffer)
        width = CVPixelBufferGetWidth(buffer)
        height = CVPixelBufferGetHeight(buffer)
        propagated = CVBufferCopyAttachments(buffer, .shouldPropagate) as NSDictionary?
        local = CVBufferCopyAttachments(buffer, .shouldNotPropagate) as NSDictionary?
    }
}

struct Surface {
    let buffer: CVPixelBuffer
    let key: Key
    let wrappers: [CVMetalTexture]
    let textures: [MTLTexture]

    init(_ buffer: CVPixelBuffer, _ context: Context, _ cache: CVMetalTextureCache) throws {
        self.buffer = buffer
        key = Key(buffer, context)
        let formats: [MTLPixelFormat]
        switch key.format {
        case kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
             kCVPixelFormatType_420YpCbCr10BiPlanarFullRange:
            formats = [.r16Unorm, .rg16Unorm]
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
             kCVPixelFormatType_420YpCbCr8BiPlanarFullRange:
            formats = [.r8Unorm, .rg8Unorm]
        default: throw Failure.invalid("unsupported format")
        }
        try check(CVPixelBufferGetPlaneCount(buffer) == 2 && key.width % 2 == 0 &&
                  key.height % 2 == 0, "expected even 4:2:0")
        var refs = [CVMetalTexture]()
        var planes = [MTLTexture]()
        for i in 0...1 {
            let w = key.width >> i, h = key.height >> i
            try check(CVPixelBufferGetWidthOfPlane(buffer, i) == w &&
                      CVPixelBufferGetHeightOfPlane(buffer, i) == h, "unexpected plane geometry")
            var ref: CVMetalTexture?
            let status = CVMetalTextureCacheCreateTextureFromImage(
                nil, cache, buffer, nil, formats[i], w, h, i, &ref)
            guard status == kCVReturnSuccess, let ref, let texture = CVMetalTextureGetTexture(ref)
            else { throw Failure.invalid("texture mapping \(i), status \(status)") }
            refs.append(ref)
            planes.append(texture)
        }
        wrappers = refs
        textures = planes
    }
}

final class Comparison {
    let cache: CVMetalTextureCache
    let queue: MTLCommandQueue
    let shader: MTLComputePipelineState
    let flag: MTLBuffer

    init() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let flag = device.makeBuffer(length: 4, options: .storageModeShared)
        else { throw Failure.invalid("Metal unavailable") }
        self.queue = queue
        self.flag = flag
        var cache: CVMetalTextureCache?
        guard CVMetalTextureCacheCreate(nil, nil, device, nil, &cache) == kCVReturnSuccess,
              let cache else { throw Failure.invalid("texture cache") }
        self.cache = cache
        let source = try String(contentsOfFile: "Compare.metal", encoding: .utf8)
        let library = try device.makeLibrary(source: source, options: nil)
        guard let function = library.makeFunction(name: "compare420")
        else { throw Failure.invalid("kernel unavailable") }
        shader = try device.makeComputePipelineState(function: function)
    }

    // A mismatched key avoids GPU work entirely. Errors must force a redraw.
    func compare(_ a: Surface, _ b: Surface) throws -> (equal: Bool, command: MTLCommandBuffer?) {
        guard a.key == b.key else { return (false, nil) }
        defer { withExtendedLifetime((a, b)) {} }
        guard let command = queue.makeCommandBuffer(), let encoder = command.makeComputeCommandEncoder()
        else { throw Failure.invalid("command encoding") }
        flag.contents().storeBytes(of: UInt32(0), as: UInt32.self)
        encoder.setComputePipelineState(shader)
        encoder.setBuffer(flag, offset: 0, index: 0)
        for (index, plane) in (a.textures + b.textures).enumerated() {
            encoder.setTexture(plane, index: index)
        }
        encoder.dispatchThreads(MTLSize(width: a.key.width / 2, height: a.key.height / 2, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: 16, height: 8, depth: 1))
        encoder.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        try check(command.status == .completed, command.error?.localizedDescription ?? "GPU failure")
        return (flag.contents().load(as: UInt32.self) == 0, command)
    }
}

// Synthetic IOSurface-backed frames. The CPU only populates the test fixtures.
enum Mutation { case none, firstY, lastY, cb, cr, storageLSB, all, padding }

func fixture(_ format: OSType, _ mutation: Mutation = .none, width: Int = 70,
             height: Int = 38) throws -> CVPixelBuffer {
    let attrs: [CFString: Any] = [kCVPixelBufferMetalCompatibilityKey: true,
                                  kCVPixelBufferIOSurfacePropertiesKey: [:] as NSDictionary,
                                  kCVPixelBufferBytesPerRowAlignmentKey: 128]
    var result: CVPixelBuffer?
    let status = CVPixelBufferCreate(nil, width, height, format, attrs as CFDictionary, &result)
    guard status == kCVReturnSuccess, let buffer = result,
          CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess
    else { throw Failure.invalid("fixture allocation") }
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    let wide = format == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange ||
               format == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
    for plane in 0...1 {
        let rows = height >> plane
        let pitch = CVPixelBufferGetBytesPerRowOfPlane(buffer, plane)
        guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, plane)
        else { throw Failure.invalid("fixture plane") }
        if mutation == .padding {
            try check(pitch > width * (wide ? 2 : 1), "fixture lacks padding")
        }
        for row in 0..<rows {
            let p = base.advanced(by: pitch * row)
            memset(p, mutation == .padding ? 0x5a : 0, pitch)
            for col in 0..<width {
                var value = (col * 13 + row * 29 + plane * 7) & (wide ? 1023 : 255)
                let last = row == rows - 1
                if mutation == .all ||
                    (plane == 0 && mutation == .firstY && row == 0 && col == 0) ||
                    (plane == 0 && mutation == .lastY && last && col == width - 1) ||
                    (plane == 1 && mutation == .cb && last && col == width - 2) ||
                    (plane == 1 && mutation == .cr && last && col == width - 1) { value ^= 1 }
                if wide {
                    var word = UInt16(value << 6)
                    if mutation == .storageLSB && plane == 0 && last && col == width - 1 { word ^= 1 }
                    p.storeBytes(of: word, toByteOffset: col * 2, as: UInt16.self)
                } else {
                    p.storeBytes(of: UInt8(value), toByteOffset: col, as: UInt8.self)
                }
            }
        }
    }
    return buffer
}

let p010 = kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
let nv12 = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange

func selfTest(_ gpu: Comparison) throws {
    let formats = [p010, nv12, kCVPixelFormatType_420YpCbCr10BiPlanarFullRange,
                   kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
    var comparisons = 0
    for format in formats {
        let a = try Surface(fixture(format), Context(), gpu.cache)
        var mutations: [Mutation] = [.none, .firstY, .lastY, .cb, .cr, .all, .padding, .none]
        if format == p010 || format == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange {
            mutations.append(.storageLSB)
        }
        for mutation in mutations {
            let b = try Surface(fixture(format, mutation), Context(), gpu.cache)
            let match = try gpu.compare(a, b)
            comparisons += 1
            try check(match.command != nil && match.equal == (mutation == .none || mutation == .padding),
                      "GPU comparison \(format) \(mutation)")
        }
    }
    let buffer = try fixture(p010)
    let a = try Surface(buffer, Context(), gpu.cache)
    let edits: [(inout Context) -> Void] = [
        { $0.generation += 1 }, { $0.formatRevision += 1 }, { $0.crop.origin.x += 0.01 },
        { $0.drawablePixels.width += 1 }, { $0.videoPixels.size.height += 1 },
        { $0.displayID += 1 }, { $0.displayRevision += 1 }, { $0.settingsRevision += 1 }
    ]
    for edit in edits {
        var context = Context()
        edit(&context)
        let miss = try gpu.compare(a, Surface(buffer, context, gpu.cache))
        try check(!miss.equal && miss.command == nil, "context invalidation")
    }
    // A valid big-endian mastering display SEI payload. Core Video can
    // discard invalid all-zero metadata before the comparison sees it.
    let mastering = Data([33, 52, 155, 170, 25, 150, 8, 252, 138, 72, 57, 8,
                          61, 19, 64, 66, 0, 152, 150, 128, 0, 0, 0, 50])
    let changes: [(CFString, CFTypeRef, CVAttachmentMode)] = [
        (kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ, .shouldPropagate),
        (kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_2020, .shouldPropagate),
        (kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_2020, .shouldPropagate),
        (kCVImageBufferChromaLocationTopFieldKey, kCVImageBufferChromaLocation_Left, .shouldPropagate),
        (kCVImageBufferMasteringDisplayColorVolumeKey, mastering as CFData, .shouldPropagate),
        (kCVImageBufferContentLightLevelInfoKey, Data([3, 232, 1, 144]) as CFData, .shouldNotPropagate)
    ]
    for (key, value, mode) in changes {
        let b = try fixture(p010)
        CVBufferSetAttachment(b, key, value, mode)
        let other = try Surface(b, Context(), gpu.cache)
        try check(CVBufferCopyAttachment(b, key, nil) != nil, "fixture metadata missing \(key)")
        let miss = try gpu.compare(a, other)
        try check(!miss.equal && miss.command == nil, "attachment invalidation \(key)")
    }
    for changed in [try fixture(kCVPixelFormatType_420YpCbCr10BiPlanarFullRange),
                    try fixture(nv12), try fixture(p010, width: 72)] {
        try check(a.key != Key(changed, Context()), "format or geometry invalidation")
    }
    let hdrA = try fixture(p010), hdrB = try fixture(p010)
    let level = kCVImageBufferContentLightLevelInfoKey
    for b in [hdrA, hdrB] {
        CVBufferSetAttachment(b, level, Data([3, 232, 1, 144]) as CFData, .shouldPropagate)
    }
    let keyA = Key(hdrA, Context())
    try check(keyA == Key(hdrB, Context()), "identical HDR metadata")
    CVBufferSetAttachment(hdrB, level, Data([4, 0, 1, 144]) as CFData, .shouldPropagate)
    try check(CVBufferCopyAttachment(hdrB, level, nil) != nil && keyA != Key(hdrB, Context()),
              "different metadata value under the same key")
    print("PASS \(comparisons) GPU comparisons, 19 context, attachment and format checks")
}

func timeComparison(_ gpu: Comparison) throws {
    let a = try Surface(fixture(p010, width: 1920, height: 1080), Context(), gpu.cache)
    for mutation in [Mutation.none, .cr, .all] {
        let b = try Surface(fixture(p010, mutation, width: 1920, height: 1080), Context(), gpu.cache)
        var gpuMS = [Double](), wallMS = [Double]()
        for index in -30..<300 {
            try autoreleasepool {
                let start = DispatchTime.now().uptimeNanoseconds
                let result = try gpu.compare(a, b)
                let elapsed = DispatchTime.now().uptimeNanoseconds - start
                guard let cmd = result.command, cmd.gpuEndTime > cmd.gpuStartTime,
                      result.equal == (mutation == .none) else { throw Failure.invalid("timing or result") }
                if index >= 0 {
                    gpuMS.append(1000 * (cmd.gpuEndTime - cmd.gpuStartTime))
                    wallMS.append(Double(elapsed) / 1e6)
                }
            }
        }
        for (label, samples) in [("GPU", gpuMS), ("host round trip", wallMS)] {
            let sorted = samples.sorted()
            let quantiles = [50, 90, 95, 99].map { p in
                "p\(p)=\(String(format: "%.4f", sorted[(p * sorted.count + 99) / 100 - 1]))"
            }
            print("P010 \(mutation) \(label) ms n=\(samples.count) \(quantiles.joined(separator: " "))")
        }
    }
}

do {
    let args = Array(CommandLine.arguments.dropFirst())
    try check(args.isEmpty || args == ["--time"], "usage: run.sh [--time]")
    let gpu = try Comparison()
    try selfTest(gpu)
    if args == ["--time"] { try timeComparison(gpu) }
} catch {
    print("FAIL \(error)")
    exit(1)
}
