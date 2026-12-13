#include <metal_stdlib>
using namespace metal;

struct ColorUniforms {
    float4 range;
    float4 matrix;
    float4 sampling;
};

struct Vertex {
    float4 position [[position]];
    float2 uv;
};

vertex Vertex videoVertex(uint index [[vertex_id]]) {
    // A single oversized triangle covers the video viewport. Texture origin is top left.
    float2 uv = float2((index << 1) & 2, index & 2);
    return {float4(uv * float2(2, -2) + float2(-1, 1), 0, 1), uv};
}

static float3 displayLinear(float3 encoded, float transfer) {
    if (transfer == 1.0f) {
        // ST 2084 EOTF. Keep the powers in float; EDR 1.0 = 100 cd/m².
        constexpr float c1 = 3424.0f / 4096, c2 = 2413.0f / 128, c3 = 2392.0f / 128;
        const float3 p = pow(encoded, 32.0f / 2523);
        return 100 * pow(max(p - c1, 0.0f) / (c2 - c3 * p), 16384.0f / 2610);
    }
    if (transfer == 2.0f) {
        return select(pow((encoded + 0.055f) / 1.055f, 2.4f), encoded / 12.92f,
                      encoded <= 0.04045f);
    }
    return pow(encoded, 2.4f); // BT.1886 with ideal black.
}

fragment half4 videoFragment(Vertex in [[stage_in]], texture2d<float> luma [[texture(0)]],
                             texture2d<float> chroma [[texture(1)]],
                             constant ColorUniforms &u [[buffer(0)]]) {
    constexpr sampler linear(coord::normalized, address::clamp_to_edge, filter::linear);
    const float y = luma.sample(linear, in.uv).r * u.range.x + u.range.y;
    const float2 c = chroma.sample(linear, in.uv + u.sampling.xy).rg * u.range.z + u.range.w;
    const float3 rgb = y + float3(u.matrix.x * c.y, dot(u.matrix.yz, c), u.matrix.w * c.x);
    return half4(half3(displayLinear(saturate(rgb), u.sampling.z)), 1.0h);
}
