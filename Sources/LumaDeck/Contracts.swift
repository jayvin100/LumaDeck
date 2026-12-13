import Foundation
import CoreVideo
import CoreMedia
import QuartzCore
import Metal

enum Quality: String, Sendable {
    // The app has a single rendering path. Other cases are offline controls.
    case playback = "Playback"
    #if LUMADECK_LAB
    case direct = "Direct"
    case spatial = "Spatial"
    case advanced = "Advanced"
    #endif
}
struct VideoFrame: @unchecked Sendable {
    let buffer: CVPixelBuffer
    let sequence: UInt64
    let arrival: CFTimeInterval
    let generation: UInt64
    var format: CMFormatDescription? = nil
    var staticHDR = StaticHDR()
}
enum FrameEvent: Sendable {
    case received, decoded, replaced, replacedAfterWait(waitMS: Double), rejected, cancelled, submitted
    case completed(gpuMS: Double, waitMS: Double = 0, gpuEnd: Double = 0)
    case presented(at: Double), skipped, failed, reused
}
typealias Measure = @Sendable (FrameEvent, UInt64, Double, UInt64) -> Void // event, sequence, arrival host time seconds, generation
struct Registration: Codable, Equatable, Sendable {
    let host: String
    let mac: Data
    let registrationKey: Data
    let sessionKey: Data
}
