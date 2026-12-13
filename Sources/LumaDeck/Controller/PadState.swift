import CTransport
import Foundation

/// Conversion between the normalized Game Controller profile and libchiaki's wire units.
/// No handles or callbacks here, so the conversions can be checked without a device.
struct PadState {
    private(set) var input = PadState.neutral
    private var nextID = 0

    static var neutral: LDInput {
        var state = LDInput()
        state.accelY = 1
        state.qw = 1
        state.touch0 = -1
        state.touch1 = -1
        return state
    }

    private static func axis(_ value: Float) -> Int16 {
        guard value.isFinite else { return 0 }
        let v = max(-1, min(value, 1))
        return Int16((v * (v < 0 ? 32768 : 32767)).rounded())
    }

    private static func trigger(_ value: Float) -> UInt8 {
        guard value.isFinite else { return 0 }
        return UInt8((max(0, min(value, 1)) * 255).rounded())
    }

    mutating func button(_ bit: Int, pressed: Bool) {
        let mask = UInt32(1) << bit
        if pressed { input.buttons |= mask } else { input.buttons &= ~mask }
    }

    mutating func stick(right: Bool, x: Float, y: Float) {
        if right { (input.rx, input.ry) = (Self.axis(x), Self.axis(-y)) }
        else { (input.lx, input.ly) = (Self.axis(x), Self.axis(-y)) }
    }

    mutating func trigger(right: Bool, value: Float) {
        if right { input.r2 = Self.trigger(value) }
        else { input.l2 = Self.trigger(value) }
    }

    mutating func controls(lx: Float, ly: Float, rx: Float, ry: Float,
                           l2: Float, r2: Float, pressed: (Int) -> Bool) {
        for bit in 0..<16 { button(bit, pressed: pressed(bit)) }
        stick(right: false, x: lx, y: ly)
        stick(right: true, x: rx, y: ry)
        trigger(right: false, value: l2)
        trigger(right: true, value: r2)
    }

    /// DualSense exposes two direction pads without an independent finger-down
    /// flag. Like the SDL MFi backend, interpret exact (0, 0) as a lift. A touch
    /// exactly at the center is therefore ambiguous. The click is independent.
    mutating func touch(secondary: Bool, x: Float, y: Float) {
        guard x.isFinite, y.isFinite, x != 0 || y != 0 else {
            if secondary { input.touch1 = -1 } else { input.touch0 = -1 }
            return
        }
        var id = secondary ? input.touch1 : input.touch0
        if id < 0 {
            let other = secondary ? input.touch0 : input.touch1
            if nextID == Int(other) { nextID = (nextID + 1) & 127 }
            id = Int8(nextID)
            nextID = (nextID + 1) & 127
        }
        let u = UInt16(((min(1, max(-1, x)) + 1) * 0.5 * 1919).rounded())
        let v = UInt16(((1 - min(1, max(-1, y))) * 0.5 * 1079).rounded())
        if secondary {
            (input.touch1, input.x1, input.y1) = (id, u, v)
        } else {
            (input.touch0, input.x0, input.y0) = (id, u, v)
        }
    }

    /// Follow the SDL MFi rotation-rate basis. Game Controller acceleration is
    /// already measured in g. Clip to the representable libchiaki feedback ranges.
    mutating func motion(acceleration a: SIMD3<Double>, rotation r: SIMD3<Double>,
                         attitude q: SIMD4<Double>?) {
        func bounded(_ v: Double, _ limit: Double) -> Float {
            v.isFinite ? Float(min(limit, max(-limit, v))) : 0
        }
        input.accelX = bounded(-a.x, 5)
        input.accelY = bounded(-a.y, 5)
        input.accelZ = bounded(-a.z, 5)
        input.gyroX = bounded(r.x, 30)
        input.gyroY = bounded(r.z, 30)
        input.gyroZ = bounded(-r.y, 30)

        // Keep a neutral orientation on devices exposing raw sensors only.
        var orientation = SIMD4<Double>(0, 0, 0, 1)
        if let q {
            let length = (q * q).sum().squareRoot()
            if length.isFinite, length > 1e-8 {
                orientation = SIMD4(q.x, q.z, -q.y, q.w) / length
            }
        }
        input.qx = Float(orientation.x)
        input.qy = Float(orientation.y)
        input.qz = Float(orientation.z)
        input.qw = Float(orientation.w)
    }
}
