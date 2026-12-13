#include <metal_stdlib>
using namespace metal;

// One patch generates all four phases. Keep the same normalized nonlinear
// luma samples as the dense model. The compositor handles range, chroma and PQ.
kernel void directional(texture2d<half> source [[texture(0)]],
                        texture2d<half> weights [[texture(1)]],
                        texture2d<half, access::write> result [[texture(2)]],
                        uint2 xy [[thread_position_in_grid]]) {
    constexpr sampler edge(coord::pixel, address::clamp_to_edge, filter::nearest);
    constexpr sampler blend(coord::pixel, address::clamp_to_edge, filter::linear);
    const float2 uv = float2(xy) + 0.5f;
    half patch[25];
    #pragma clang loop unroll(full)
    for (int i = 0; i < 25; ++i) {
        patch[i] = source.sample(edge, uv + float2(i % 5 - 2, i / 5 - 2)).r;
    }

    // Diagonal gradients in the four 2×2 cells surrounding the center.
    // The tensor's double-angle coordinates wrap continuously. Coherence
    // and gradient strength pull weak or ambiguous patches towards zero.
    const float4 a = float4(patch[12], patch[13], patch[17], patch[18])
                   - float4(patch[6], patch[7], patch[11], patch[12]);
    const float4 b = float4(patch[7], patch[8], patch[12], patch[13])
                   - float4(patch[11], patch[12], patch[16], patch[17]);
    const float aa = dot(a, a), bb = dot(b, b);
    const float2 tensor = float2(2 * dot(a, b), aa - bb) / (aa + bb + 0.01f);
    const float2 tile = clamp(3.5f + 3.0f * tensor, 0.5f, 6.5f);

    // Mirror train.cpp's order. Each feature uses its own 7×7 tile with
    // continuously interpolated RGBA weights for TL, TR, BL, BR.
    const float center = float(patch[12]);
    float4 y = float4(center);
    #pragma clang loop unroll(full)
    for (int i = 0; i < 24; ++i) {
        float d = float(patch[i + (i >= 12)]) - center;
        y += d * float4(weights.sample(blend, tile + float2(i * 7, 0)));
    }
    #pragma clang loop unroll(full)
    for (int i = 0; i < 8; ++i) {
        int j = i + (i >= 4);
        float d = abs(float(patch[6 + 5 * (j / 3) + j % 3]) - center);
        y += d * float4(weights.sample(blend, tile + float2((i + 24) * 7, 0)));
    }

    half4 phases = half4(y);
    result.write(half4(phases.x), 2 * xy);
    result.write(half4(phases.y), 2 * xy + uint2(1, 0));
    result.write(half4(phases.z), 2 * xy + uint2(0, 1));
    result.write(half4(phases.w), 2 * xy + uint2(1, 1));
}
