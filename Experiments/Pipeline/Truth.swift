import CryptoKit
import Foundation
import Metal

/// Untimed comparison against Scene.metal's full-resolution, pre-downsample RGB.
final class Truth {
    private struct Pair: Decodable {
        let clip, rgb: String
        let interval: Int? // Earlier manifests sampled every sixth frame.
    }
    private var interval: Int { pair.interval ?? 6 }
    private let encodedPQ: Bool
    private let pair: Pair
    // Replay submits all access units in order on one queue. RGB files are
    // visited in order on the decoder queue. Read both only after its drain.
    private var clipHash = SHA256()
    private var rgbHash = SHA256()

    func observe(_ compressed: UnsafeRawBufferPointer) {
        clipHash.update(bufferPointer: compressed)
    }

    private static let width = 3024, height = 1701, block = 48
    private static let groups = width / block * height
    private let state: MTLComputePipelineState
    private let sums, lastError: MTLBuffer
    private var next = 0, pending: Int?
    private var total = Score()
    private var previousRMSE: Double?
    private var changes = 0, changeSum = 0.0, largestChange = 0.0

    init(device: MTLDevice, encodedPQ: Bool = false) throws {
        self.encodedPQ = encodedPQ
        let path = URL(fileURLWithPath: ".build/reference/pair.json")
        pair = try JSONDecoder().decode(Pair.self, from: Data(contentsOf: path))
        guard [1, 6].contains(pair.interval ?? 6) else { stop("Unsupported truth interval") }
        let options = MTLCompileOptions()
        options.mathMode = .safe
        let library = try device.makeLibrary(source: """
        #include <metal_stdlib>
        using namespace metal;
        constant uint width = \(Self.width), height = \(Self.height), block = \(Self.block);

        float3 referenceRGB(device const ushort *rgb, uint pixel) {
            uint k = 3 * pixel;
            return float3(rgb[k], rgb[k + 1], rgb[k + 2]);
        }

        // As in Appearance, EDR 1.0 = 100 cd/m². Keep fractional PQ steps.
        float3 pq(float3 rgb) {
            float3 v = pow(max(rgb, 0.f) * 0.01f, 2610.f / 16384.f);
            return 1023.f * pow((3424.f / 4096.f + 2413.f / 128.f * v) /
                                (1.f + 2392.f / 128.f * v), 2523.f / 32.f);
        }

        kernel void score(texture2d<float, access::read> target [[texture(0)]],
                          device const ushort *rgb [[buffer(0)]],
                          device float4 *records [[buffer(1)]],
                          device packed_float3 *previous [[buffer(2)]],
                          constant uint &comparePrevious [[buffer(3)]],
                          uint group [[thread_position_in_grid]]) {
            uint start = group * block, y = start / width;
            float4 errors = 0, regions = 0, other = 0, temporal = 0;
            for (uint j = 0; j < block; ++j) {
                uint i = start + j, x = i % width;
                float3 actual = target.read(uint2(x, y + 131)).rgb;
                float3 ref = referenceRGB(rgb, i);
                if (!all(isfinite(actual)) || any(ref > 1023.f)) {
                    errors.x = INFINITY;
                    break;
                }
                float3 encoded = \(encodedPQ ? "actual * 1023.f" : "pq(actual)");
                float3 residual = encoded - ref;
                float3 d = abs(residual);
                bool hud = x >= 56 && x < 504 && y >= 58 && y < 172;
                if (comparePrevious) {
                    float3 delta = residual - float3(previous[i]);
                    float energy = dot(delta, delta);
                    temporal.xy += float2(energy, 1);
                    if (hud) temporal.zw += float2(energy, 1);
                }
                previous[i] = packed_float3(residual);
                float squared = dot(d, d);
                errors += float4(squared, d.r + d.g + d.b, float(any(d > 4.f)),
                                 float(any(actual < 0.f)));

                // Masks depend only on the source. Include both sides of a sharp edge.
                bool edge = (x > 0 && any(abs(ref - referenceRGB(rgb, i - 1)) >= 32.f)) ||
                            (x + 1 < width && any(abs(ref - referenceRGB(rgb, i + 1)) >= 32.f)) ||
                            (y > 0 && any(abs(ref - referenceRGB(rgb, i - width)) >= 32.f)) ||
                            (y + 1 < height && any(abs(ref - referenceRGB(rgb, i + width)) >= 32.f));
                if (edge) regions.xy += float2(squared, 1);
                if (any(ref >= 668.f)) regions.zw += float2(squared, 1);
                // Fixed HUD panel in overlay(), in picture coordinates.
                if (hud) other.xy += float2(squared, 1);
                other.z = max(other.z, max(d.r, max(d.g, d.b)));
                other.w += 1.f;
            }
            records[group * 4] = errors;
            records[group * 4 + 1] = regions;
            records[group * 4 + 2] = other;
            records[group * 4 + 3] = temporal;
        }
        """, options: options)
        guard let kernel = library.makeFunction(name: "score"),
              let residual = device.makeBuffer(length: Self.width * Self.height * 3 * MemoryLayout<Float>.stride,
                                               options: .storageModePrivate),
              let results = device.makeBuffer(length: Self.groups * 4 * MemoryLayout<SIMD4<Float>>.stride,
                                              options: .storageModeShared) else {
            stop("Cannot allocate reference comparator")
        }
        lastError = residual
        sums = results
        state = try device.makeComputePipelineState(function: kernel)
    }

    func encode(_ target: MTLTexture, index: Int, command: MTLCommandBuffer) throws {
        guard index == next, index < 120, pending == nil else { stop("Unexpected truth frame \(index)") }
        pending = index
        guard index.isMultiple(of: interval) else { return }
        guard target.width == Self.width, target.height == 1964, target.pixelFormat == (encodedPQ ? .rgba16Unorm : .rgba16Float),
              target.usage.contains(.shaderRead) else { stop("Invalid truth target") }
        let path = String(format: ".build/reference/%03d.rgb", index)
        // Packed little-endian UInt16 triplets on arm64. The command retains this
        // frame's buffer through GPU completion. Only signed errors carry forward.
        guard let bytes = try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe),
              bytes.count == Self.width * Self.height * 6 else { stop("Missing or malformed \(path)") }
        guard let rgb = target.device.makeBuffer(length: bytes.count, options: .storageModeShared),
              let test = command.makeComputeCommandEncoder() else { stop("No truth comparison encoder") }
        rgbHash.update(data: bytes)
        bytes.copyBytes(to: rgb.contents().assumingMemoryBound(to: UInt8.self), count: bytes.count)
        test.setComputePipelineState(state)
        test.setTexture(target, index: 0)
        test.setBuffer(rgb, offset: 0, index: 0)
        test.setBuffer(sums, offset: 0, index: 1)
        test.setBuffer(lastError, offset: 0, index: 2)
        var withinShot: UInt32 = index == 0 || index == 60 ? 0 : 1
        test.setBytes(&withinShot, length: 4, index: 3)
        test.dispatchThreads(MTLSize(width: Self.groups, height: 1, depth: 1),
                             threadsPerThreadgroup: MTLSize(width: 128, height: 1, depth: 1))
        test.endEncoding()
    }

    func collect(index: Int) {
        guard pending == index else { stop("Unmatched truth collection \(index)") }
        pending = nil
        next += 1
        guard index.isMultiple(of: interval) else { return }
        let records = sums.contents().assumingMemoryBound(to: SIMD4<Float>.self)
        var frame = Score()
        for i in stride(from: 0, to: Self.groups * 4, by: 4) {
            frame.add(SIMD4(records[i]), SIMD4(records[i + 1]), SIMD4(records[i + 2]), SIMD4(records[i + 3]))
        }
        guard frame.rmse.isFinite, frame.pixels == Double(Self.width * Self.height) else {
            stop("Invalid RGB or incomplete truth comparison on frame \(index)")
        }
        let compare = index != 0 && index != 60
        guard frame.temporal.y == (compare ? frame.pixels : 0),
              frame.temporal.w == (compare ? frame.other.y : 0), frame.temporal.x.isFinite else {
            stop("Incomplete temporal comparison")
        }
        total.add(frame.errors, frame.regions, frame.other, frame.temporal)
        // Compare sampled frame-level errors within each shot. Skip the
        // day/night cut. This does not measure motion-compensated error or shimmer.
        if let previousRMSE, index != 60 {
            let change = abs(frame.rmse - previousRMSE)
            changes += 1
            changeSum += change
            largestChange = max(largestChange, change)
        }
        previousRMSE = frame.rmse
        frame.printScore("\(encodedPQ ? "HQ" : "truth") frame \(index)")
    }

    func report(label: String = "truth") {
        guard next == 120, changes == 120 / interval - 2 else { stop("Incomplete truth comparison") }
        func hex(_ hash: SHA256) -> String {
            hash.finalize().map { String(format: "%02x", $0) }.joined()
        }
        guard hex(clipHash) == pair.clip, hex(rgbHash) == pair.rgb else {
            stop("Reference pair mismatch. Regenerate both with Experiments/Reference/run.sh")
        }
        total.printScore("\(label) aggregate", extra: ["frames": Double(120 / interval), "withinShotPairs": Double(changes),
            "meanAbsRMSEChange": changeSum / Double(changes), "maxAbsRMSEChange": largestChange])
    }

    private struct Score {
        // Pool channel sums and pixel counts before taking roots, including
        // for masks whose areas change between frames.
        var errors = SIMD4<Double>.zero, regions = SIMD4<Double>.zero, other = SIMD4<Double>.zero
        var temporal = SIMD4<Double>.zero
        var pixels: Double { other.w }
        var rmse: Double { sqrt(errors.x / (3 * pixels)) }

        mutating func add(_ e: SIMD4<Double>, _ r: SIMD4<Double>, _ o: SIMD4<Double>, _ t: SIMD4<Double>) {
            temporal += t
            errors += e
            regions += r
            other.x += o.x
            other.y += o.y
            other.z = max(other.z, o.z)
            other.w += o.w
        }

        func printScore(_ label: String, extra: [String: Double] = [:]) {
            let values: [String: Double?] = [
                "pixels": pixels, "rmse": rmse, "mae": errors.y / (3 * pixels), "peak": other.z,
                "fractionOver4": errors.z / pixels, "fractionNegative": errors.w / pixels,
                "edgePixels": regions.y, "edgeRMSE": regions.y > 0 ? sqrt(regions.x / (3 * regions.y)) : nil,
                "highlightPixels": regions.w, "highlightRMSE": regions.w > 0 ? sqrt(regions.z / (3 * regions.w)) : nil,
                "deltaRMSE": temporal.y > 0 ? sqrt(temporal.x / (3 * temporal.y)) : nil,
                "hudDeltaRMSE": temporal.w > 0 ? sqrt(temporal.z / (3 * temporal.w)) : nil,
                "hudPixels": other.y, "hudRMSE": sqrt(other.x / (3 * other.y))
            ]
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            guard let data = try? encoder.encode(values.merging(extra) { _, rhs in rhs }) else {
                stop("Cannot encode truth scores")
            }
            print(label, String(decoding: data, as: UTF8.self))
        }
    }
}
