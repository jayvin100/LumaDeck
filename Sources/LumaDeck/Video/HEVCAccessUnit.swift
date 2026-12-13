import CoreMedia
import Foundation

/// One libchiaki callback contains a profile header or one complete low-delay picture.
/// Accept both Annex B prefix lengths. Preserve NAL headers, emulation prevention
/// bytes, SEI and all slices. Only the compressed payload leaves borrowed storage.
struct HEVCAccessUnit {
    let parameters: [UInt8: Data]
    let headerSEI: [Data]
    let hdr: StaticHDR
    let picture: CMBlockBuffer?
    let randomAccess: Bool

    init?(_ bytes: UnsafeRawBufferPointer) throws {
        guard !bytes.isEmpty, bytes.count <= 16 * 1024 * 1024 else { return nil }

        var ranges: [Range<Int>] = []
        var start = 0
        var zeros = 0
        for i in bytes.indices {
            let byte = bytes[i]
            if byte == 0 {
                zeros += 1
                continue
            }
            if byte == 1, zeros >= 2 {
                if start != 0 {
                    guard start < i - zeros, ranges.count < 4096 else { return nil }
                    ranges.append(start..<(i - zeros))
                }
                start = i + 1
            } else if start == 0 {
                return nil
            }
            zeros = 0
        }
        guard start > 0, start < bytes.count - zeros else { return nil }
        ranges.append(start..<(bytes.count - zeros))

        var sets: [UInt8: Data] = [:]
        var payload: [Range<Int>] = []
        var sliceType: UInt8?
        var metadata = StaticHDR()
        for range in ranges {
            let i = range.lowerBound
            guard range.count >= 3, bytes[i] & 0x80 == 0, bytes[i+1] & 7 != 0 else { return nil }
            let type = (bytes[i] >> 1) & 63
            if (32...34).contains(type) {
                guard sliceType == nil, sets[type] == nil else { return nil }
                sets[type] = Data(bytes[range])
                continue
            }
            if type == 39 || type == 40 {
                metadata.read(bytes[range].dropFirst(2))
            }
            if type < 32 {
                // Reject a truncated picture or multiple pictures in a single callback.
                let firstSlice = bytes[i+2] & 0x80 != 0
                guard firstSlice == (sliceType == nil), sliceType == nil || sliceType == type else {
                    return nil
                }
                sliceType = type
            }
            payload.append(range)
        }
        hdr = metadata
        parameters = sets
        guard let sliceType else {
            headerSEI = payload.compactMap { range in
                let type = (bytes[range.lowerBound] >> 1) & 63
                return type == 39 || type == 40 ? Data(bytes[range]) : nil
            }
            randomAccess = false
            picture = nil
            return
        }
        headerSEI = []
        randomAccess = (16...21).contains(sliceType)
        let length = payload.reduce(0) { $0 + 4 + $1.count }
        let block = try CMBlockBuffer(length: length, flags: .assureMemoryNow)
        try block.withUnsafeMutableBytes { destination in
            var offset = 0
            for range in payload {
                destination.storeBytes(of: UInt32(range.count).bigEndian, toByteOffset: offset, as: UInt32.self)
                offset += 4
                destination[offset..<(offset + range.count)].copyBytes(from: bytes[range])
                offset += range.count
            }
        }
        picture = block
    }
}
