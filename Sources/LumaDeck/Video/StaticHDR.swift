import Foundation

/// ISO/IEC 23008-2 SEI values match the big-endian byte layouts expected by
/// kCVImageBufferMasteringDisplayColorVolumeKey and ContentLightLevelInfoKey.
/// Keep the original compressed NAL untouched for the hardware decoder.
struct StaticHDR: Equatable, Sendable {
    private(set) var display: Data?
    private(set) var light: Data?

    mutating func merge(_ other: Self) {
        if let value = other.display { display = value }
        if let value = other.light { light = value }
    }

    mutating func read(_ escaped: Slice<UnsafeRawBufferPointer>) {
        // Limit work on user-data messages. The original still goes to VT.
        guard escaped.count <= 65536 else { return }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(escaped.count)
        var zeroes = 0
        for byte in escaped {
            if zeroes == 2 && byte == 3 {
                zeroes = 0
                continue
            }
            bytes.append(byte)
            zeroes = byte == 0 ? zeroes + 1 : 0
        }
        // Exclude rbsp_trailing_bits from message sizes, including a
        // truncated payload whose last byte is the trailing 0x80 itself.
        guard bytes.last == 0x80 else { return }
        bytes.removeLast()
        var index = 0
        func readNumber() -> Int? {
            var value = 0
            while index < bytes.count {
                let part = bytes[index]
                index += 1
                value += Int(part)
                if part != 255 { return value }
            }
            return nil
        }
        while index + 1 < bytes.count {
            guard let type = readNumber(), let length = readNumber(),
                  length <= bytes.count - index else { return }
            if type == 137 && length == 24 {
                display = Data(bytes[index..<(index + length)])
            } else if type == 144 && length == 4 {
                light = Data(bytes[index..<(index + length)])
            }
            index += length
        }
    }
}
