#include <metal_stdlib>
using namespace metal;

// Matrices are ordered by tap, input quartet, then output quartet.
// Each thread computes one packed site. The unrolled accumulators and
// final shuffle stay in registers.
struct Weights {
    half4x4 extract[9 * 4];
    half4x4 map[3][9 * 16];
    half4x4 project[9 * 16];
    half4 bias[3][4];
};

struct Site {
    half4 v[4];
};

static inline half4 packLuma(texture2d<half, access::read> src, uint2 site) {
    uint2 p = site * 2;
    return half4(src.read(p).r, src.read(p + uint2(1, 0)).r,
                 src.read(p + uint2(0, 1)).r, src.read(p + uint2(1, 1)).r);
}

kernel void packedExtract(texture2d<half, access::read> src [[texture(0)]],
                          texture2d_array<half, access::write> dst [[texture(1)]],
                          constant Weights &w [[buffer(0)]],
                          uint2 xy [[thread_position_in_grid]]) {
    Site sum = {};
    const half center = src.read(2 * xy).r;
    int2 last = int2(dst.get_width(), dst.get_height()) - 1;
    #pragma clang loop unroll(full)
    for (int tap = 0; tap < 9; ++tap) {
        int2 p = clamp(int2(xy) + int2(tap % 3, tap / 3) - 1, int2(0), last);
        // The trained filters sum to zero. Subtraction keeps flat areas
        // exactly zero even after rounding the weights to half.
        half4 x = packLuma(src, uint2(p)) - center;
        #pragma clang loop unroll(full)
        for (int o = 0; o < 4; ++o) sum.v[o] += w.extract[tap * 4 + o] * x;
    }
    for (int o = 0; o < 4; ++o) dst.write(sum.v[o], xy, o);
}

static inline Site convolve(texture2d_array<half> src, constant half4x4 *weights, uint2 xy) {
    constexpr sampler edge(coord::pixel, address::clamp_to_edge, filter::nearest);
    Site sum = {};
    #pragma clang loop unroll(full)
    for (int tap = 0; tap < 9; ++tap) {
        float2 uv = float2(xy) + float2(tap % 3, tap / 3) - 0.5f;
        #pragma clang loop unroll(full)
        for (int i = 0; i < 4; ++i) {
            half4 x = src.sample(edge, uv, i);
            #pragma clang loop unroll(full)
            for (int o = 0; o < 4; ++o)
                sum.v[o] += weights[16 * tap + 4 * i + o] * x;
        }
    }
    return sum;
}

kernel void packedMap(texture2d_array<half> src [[texture(0)]],
                      texture2d_array<half, access::write> dst [[texture(1)]],
                      texture2d_array<half, access::read> skip [[texture(2)]],
                      constant Weights &w [[buffer(0)]],
                      constant uint &layer [[buffer(1)]],
                      uint2 xy [[thread_position_in_grid]]) {
    Site sum = convolve(src, w.map[layer], xy);
    #pragma clang loop unroll(full)
    for (int o = 0; o < 4; ++o) {
        half4 b = w.bias[layer][o];
        half4 x = sum.v[o] + b;
        half4 y = max(x, x * 0.125h) - max(b, b * 0.125h);
        if (layer == 2) y += skip.read(xy, o);
        dst.write(y, xy, o);
    }
}

kernel void packedProject(texture2d_array<half> src [[texture(0)]],
                          texture2d<half, access::write> dst [[texture(1)]],
                          texture2d<half, access::read> luma [[texture(2)]],
                          constant Weights &w [[buffer(0)]],
                          uint2 xy [[thread_position_in_grid]]) {
    Site rows = convolve(src, w.project, xy);
    half4 base = packLuma(luma, xy);
    #pragma clang loop unroll(full)
    for (int y = 0; y < 4; ++y) {
        half4 row = rows.v[y] + (y < 2 ? base.xxyy : base.zzww);
        #pragma clang loop unroll(full)
        for (int x = 0; x < 4; ++x) dst.write(half4(row[x]), xy * 4 + uint2(x, y));
    }
}
