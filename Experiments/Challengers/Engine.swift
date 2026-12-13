import Metal

/// The lab is deliberately a separate executable. No trained weights,
/// adaptive policy or additional quality options enter the app bundle.
enum Challenger: String {
    case packed = "Packed", directional = "Directional", hybrid = "Hybrid"

    typealias Upscale = (MTLTexture, MTLCommandBuffer) throws -> MTLTexture
    func make(_ device: MTLDevice) throws -> Upscale {
        switch self {
        case .packed: return try Packed(device: device).encode
        case .directional: return try Directional(device: device).encode
        case .hybrid: return try Hybrid(device: device).encode
        }
    }
}
