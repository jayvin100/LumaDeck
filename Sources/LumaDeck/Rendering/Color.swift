import CoreMedia
import CoreVideo
import Metal
import QuartzCore

struct RenderError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

// Matches Video.metal. Keep these fields aligned even when Swift packs scalar values.
struct ColorUniforms {
    var range: SIMD4<Float>       // Y scale, Y bias, C scale, C bias
    var matrix: SIMD4<Float>      // Rcr, Gcb, Gcr, Bcb
    var sampling: SIMD4<Float>    // chroma UV phase, transfer, reserved
    var tone = SIMD4<Float>(repeating: 0) // PQ code of the content peak, knee, display peak. Zero is off.
}

/// BT.2390 roll-off parameters for Video.metal. EDR 1.0 is 100 cd/m².
enum ToneMap {
    /// ST 2084 inverse EOTF.
    static func code(_ edr: Float) -> Float {
        let y = pow(max(edr, 0) / 100, 2610.0 / 16384)
        return pow((3424.0 / 4096 + 2413.0 / 128 * y) / (1 + 2392.0 / 128 * y), 2523.0 / 32)
    }

    /// Zero leaves the picture untouched: the display reaches the content
    /// peak, or its headroom is not known yet.
    static func uniform(peak: Float, headroom: Float) -> SIMD4<Float> {
        guard headroom >= 1, peak > headroom else { return SIMD4(repeating: 0) }
        let top = code(peak), target = code(headroom) / top
        return SIMD4(top, max(0, 1.5 * target - 0.5), target, 0)
    }
}

struct ColorOutput: Equatable {
    let primaries: String
    let hdr: Bool
    let displayInfo: Data?
    let contentInfo: Data?

    #if LUMADECK_LAB
    /// Lab reference. Hands highlights to the system tone mapper, as builds
    /// through 14 did. That path is composited.
    nonisolated(unsafe) static var labSystemToneMap = false
    #endif

    /// The stream's own peak in cd/m²: the content light level, else the
    /// mastering display. Nil when it declares neither.
    var declaredPeak: Float? {
        func word(_ data: Data?, _ offset: Int, _ length: Int) -> UInt32 {
            guard let data, data.count >= offset + length else { return 0 }
            return data.dropFirst(offset).prefix(length).reduce(0) { $0 << 8 | UInt32($1) }
        }
        let light = Float(word(contentInfo, 0, 2))
        let mastering = Float(word(displayInfo, 16, 4)) / 10000
        return (1...10000).contains(light) ? light : (1...10000).contains(mastering) ? mastering : nil
    }

    /// Content peak in EDR units. An undeclared stream is treated as 1000 cd/m².
    var peak: Float { (declaredPeak ?? 1000) / 100 }

    func apply(to layer: CAMetalLayer) throws {
        guard let space = CGColorSpace(name: primaries as CFString) else {
            throw RenderError("Could not create the video color space.")
        }
        layer.colorspace = space
        layer.wantsExtendedDynamicRangeContent = hdr
        #if LUMADECK_LAB
        if Self.labSystemToneMap {
            layer.edrMetadata = hdr ? .hdr10(displayInfo: displayInfo, contentInfo: contentInfo,
                                             opticalOutputScale: 100) : nil
            return
        }
        #endif
        // System tone mapping needs the compositor. Video.metal rolls the
        // highlights off instead, so the layer can go straight to the display.
        layer.edrMetadata = nil
    }
}

struct VideoColor {
    let lumaFormat: MTLPixelFormat
    let chromaFormat: MTLPixelFormat
    let uniforms: ColorUniforms
    let output: ColorOutput

    init(_ frame: VideoFrame) throws {
        let image = frame.buffer
        let width = CVPixelBufferGetWidth(image)
        let height = CVPixelBufferGetHeight(image)
        guard width > 0, height > 0, CVPixelBufferGetPlaneCount(image) == 2,
              CVPixelBufferGetWidthOfPlane(image, 0) == width,
              CVPixelBufferGetHeightOfPlane(image, 0) == height,
              CVPixelBufferGetWidthOfPlane(image, 1) * 2 == width,
              CVPixelBufferGetHeightOfPlane(image, 1) * 2 == height else {
            throw RenderError("Expected two 4:2:0 video planes with even dimensions.")
        }

        let tenBit: Bool, full: Bool
        switch CVPixelBufferGetPixelFormatType(image) {
        case kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange: (tenBit, full) = (true, false)
        case kCVPixelFormatType_420YpCbCr10BiPlanarFullRange: (tenBit, full) = (true, true)
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange: (tenBit, full) = (false, false)
        case kCVPixelFormatType_420YpCbCr8BiPlanarFullRange: (tenBit, full) = (false, true)
        default: throw RenderError("Unsupported video pixel format.")
        }
        lumaFormat = tenBit ? .r16Unorm : .r8Unorm
        chromaFormat = tenBit ? .rg16Unorm : .rg8Unorm
        // x420/xf20 store the code in the upper ten bits of a 16-bit UNORM.
        let codeScale: Float = tenBit ? 65535.0 / 64 : 255
        let depth: Float = tenBit ? 4 : 1
        let maxCode: Float = tenBit ? 1023 : 255
        let ySpan = full ? maxCode : 219 * depth
        let cSpan = full ? maxCode : 224 * depth
        let range = SIMD4(codeScale / ySpan, full ? 0 : -16 * depth / ySpan,
                          codeScale / cSpan, -128 * depth / cSpan)

        // Prefer per-frame attachments. Some streams supply only format extensions.
        func tag(_ value: CFString) -> String { value as String }
        func attachment(_ key: CFString) -> CFTypeRef? {
            CVBufferCopyAttachment(image, key, nil)
                ?? frame.format.flatMap { CMFormatDescriptionGetExtension($0, extensionKey: key) }
        }
        func sei(_ key: CFString, length: Int, stream: Data?) -> Data? {
            if let value = CVBufferCopyAttachment(image, key, nil) as? Data, value.count == length {
                return value
            }
            if let stream, stream.count == length { return stream }
            guard let format = frame.format,
                  let data = CMFormatDescriptionGetExtension(format, extensionKey: key) as? Data,
                  data.count == length else { return nil }
            return data
        }

        let transfer: Float
        switch attachment(kCVImageBufferTransferFunctionKey) as? String {
        case tag(kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ): transfer = 1
        case tag(kCVImageBufferTransferFunction_sRGB): transfer = 2
        case nil, tag(kCVImageBufferTransferFunction_ITU_R_709_2),
             tag(kCVImageBufferTransferFunction_ITU_R_2020): transfer = 0
        default: throw RenderError("Unsupported video transfer function. Use PQ, Rec. 709 or sRGB.")
        }
        let pq = transfer == 1
        let matrix = attachment(kCVImageBufferYCbCrMatrixKey) as? String
        let primaries = attachment(kCVImageBufferColorPrimariesKey) as? String
        let rec2020 = pq || matrix == tag(kCVImageBufferYCbCrMatrix_ITU_R_2020)
            || primaries == tag(kCVImageBufferColorPrimaries_ITU_R_2020)
        let colorSpace: CFString
        switch primaries {
        case tag(kCVImageBufferColorPrimaries_ITU_R_2020): colorSpace = CGColorSpace.extendedLinearITUR_2020
        case tag(kCVImageBufferColorPrimaries_ITU_R_709_2): colorSpace = CGColorSpace.extendedLinearSRGB
        case tag(kCVImageBufferColorPrimaries_P3_D65): colorSpace = CGColorSpace.extendedLinearDisplayP3
        case nil: colorSpace = rec2020 ? CGColorSpace.extendedLinearITUR_2020 : CGColorSpace.extendedLinearSRGB
        default: throw RenderError("Unsupported video color primaries.")
        }
        output = ColorOutput(primaries: colorSpace as String, hdr: pq,
                            displayInfo: pq ? sei(kCVImageBufferMasteringDisplayColorVolumeKey, length: 24, stream: frame.staticHDR.display) : nil,
                            contentInfo: pq ? sei(kCVImageBufferContentLightLevelInfoKey, length: 4, stream: frame.staticHDR.light) : nil)

        let kr: Float, kb: Float
        switch matrix {
        case tag(kCVImageBufferYCbCrMatrix_ITU_R_2020): (kr, kb) = (0.2627, 0.0593)
        case tag(kCVImageBufferYCbCrMatrix_ITU_R_709_2): (kr, kb) = (0.2126, 0.0722)
        case tag(kCVImageBufferYCbCrMatrix_ITU_R_601_4): (kr, kb) = (0.299, 0.114)
        case nil: (kr, kb) = rec2020 ? (0.2627, 0.0593) : (0.2126, 0.0722)
        default: throw RenderError("Unsupported YCbCr matrix.")
        }
        let kg = 1 - kr - kb
        let r = 2 * (1 - kr), b = 2 * (1 - kb)
        let coefficients = SIMD4(r, -kb * b / kg, -kr * r / kg, b)

        // Coordinates refer to the original luma, even after a 2x neural pass.
        let x = 0.5 / Float(width), y = 0.5 / Float(height)
        let offset: SIMD2<Float>
        switch attachment(kCVImageBufferChromaLocationTopFieldKey) as? String {
        case tag(kCVImageBufferChromaLocation_Center): offset = .zero
        case tag(kCVImageBufferChromaLocation_TopLeft): offset = SIMD2(x, y)
        case tag(kCVImageBufferChromaLocation_Top): offset = SIMD2(0, y)
        case tag(kCVImageBufferChromaLocation_BottomLeft): offset = SIMD2(x, -y)
        case tag(kCVImageBufferChromaLocation_Bottom): offset = SIMD2(0, -y)
        case nil, tag(kCVImageBufferChromaLocation_Left): offset = SIMD2(x, 0)
        default: throw RenderError("Unsupported chroma siting.")
        }
        uniforms = ColorUniforms(range: range, matrix: coefficients, sampling: SIMD4(offset.x, offset.y, transfer, 0))
    }
}
