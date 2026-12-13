// Appended to the production shader solely by the offline pipeline runner.
// Catmull-Rom at 1.575x for luma and 3.15x for chroma. At high contrast,
// limit the result to the extrema of the four enclosing texels before PQ.
static float4 cubicWeights(float t) {
    const float a = t * t, b = a * t;
    return float4(-0.5f*t + a - 0.5f*b, 1.0f - 2.5f*a + 1.5f*b,
                  0.5f*t + 2.0f*a - 1.5f*b, -0.5f*a + 0.5f*b);
}

static float2 cubicSample(texture2d<float> image, float2 uv) {
    constexpr sampler nearest(coord::pixel, address::clamp_to_edge, filter::nearest);
    float2 p = uv * float2(image.get_width(), image.get_height()) - 0.5f;
    float2 xy = floor(p), phase = p - xy;
    float4 wx = cubicWeights(phase.x), wy = cubicWeights(phase.y);
    float2 value = 0.0f, lo = 1.0f, hi = 0.0f;
    #pragma clang loop unroll(full)
    for (int y = 0; y < 4; ++y) {
        float2 row = 0.0f;
        #pragma clang loop unroll(full)
        for (int x = 0; x < 4; ++x) {
            float2 pixel = image.sample(nearest, xy + float2(x, y) - 0.5f).rg;
            row += wx[x] * pixel;
            if (x >= 1 && x <= 2 && y >= 1 && y <= 2) {
                lo = min(lo, pixel);
                hi = max(hi, pixel);
            }
        }
        value += wy[y] * row;
    }
    return clamp(value, lo, hi);
}

fragment half4 cubicFragment(Vertex in [[stage_in]], texture2d<float> luma [[texture(0)]],
                             texture2d<float> chroma [[texture(1)]],
                             constant ColorUniforms &u [[buffer(0)]]) {
    const float y = cubicSample(luma, in.uv).r * u.range.x + u.range.y;
    const float2 c = cubicSample(chroma, in.uv + u.sampling.xy) * u.range.z + u.range.w;
    const float3 rgb = y + float3(u.matrix.x * c.y, dot(u.matrix.yz, c), u.matrix.w * c.x);
    return half4(half3(displayLinear(saturate(rgb), u.sampling.z)), 1.0h);
}
