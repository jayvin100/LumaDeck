#include <metal_stdlib>
using namespace metal;

struct ColorUniforms {
    float4 range;
    float4 matrix;
    float4 sampling;
    float4 tone;       // PQ code of the content peak, knee, display peak (both relative to x). Zero x is off.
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

// ST 2084 EOTF. Keep the powers in float; EDR 1.0 = 100 cd/m².
static float3 pqLinear(float3 encoded) {
    constexpr float c1 = 3424.0f / 4096, c2 = 2413.0f / 128, c3 = 2392.0f / 128;
    const float3 p = pow(encoded, 32.0f / 2523);
    return 100 * pow(max(p - c1, 0.0f) / (c2 - c3 * p), 16384.0f / 2610);
}

static float3 displayLinear(float3 encoded, float transfer) {
    if (transfer == 1.0f) return pqLinear(encoded);
    if (transfer == 2.0f) {
        return select(pow((encoded + 0.055f) / 1.055f, 2.4f), encoded / 12.92f,
                      encoded <= 0.04045f);
    }
    return pow(encoded, 2.4f); // BT.1886 with ideal black.
}

// BT.2390 highlight roll-off on the largest channel, in PQ code space. Colors
// at or below the knee pass through. The declared content peak, and anything
// above it, lands on the display peak. Scaling all channels keeps the hue.
static float3 rollOff(float3 linear, float3 encoded, float4 tone) {
    if (tone.x <= 0.0f) return linear;
    const float code = min(max(max(encoded.r, encoded.g), encoded.b) / tone.x, 1.0f);
    if (code <= tone.y) return linear;
    const float t = (code - tone.y) / (1 - tone.y), t2 = t * t, t3 = t2 * t;
    const float mapped = (2 * t3 - 3 * t2 + 1) * tone.y + (t3 - 2 * t2 + t) * (1 - tone.y)
                       + (3 * t2 - 2 * t3) * tone.z;
    const float peak = max(max(linear.r, linear.g), linear.b);
    return linear * (pqLinear(float3(mapped * tone.x)).x / peak);
}

fragment half4 videoFragment(Vertex in [[stage_in]], texture2d<float> luma [[texture(0)]],
                             texture2d<float> chroma [[texture(1)]],
                             constant ColorUniforms &u [[buffer(0)]]) {
    constexpr sampler linear(coord::normalized, address::clamp_to_edge, filter::linear);
    const float y = luma.sample(linear, in.uv).r * u.range.x + u.range.y;
    const float2 c = chroma.sample(linear, in.uv + u.sampling.xy).rg * u.range.z + u.range.w;
    const float3 rgb = y + float3(u.matrix.x * c.y, dot(u.matrix.yz, c), u.matrix.w * c.x);
    const float3 encoded = saturate(rgb);
    return half4(half3(rollOff(displayLinear(encoded, u.sampling.z), encoded, u.tone)), 1.0h);
}
