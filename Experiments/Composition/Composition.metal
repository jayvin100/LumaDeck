// Offline only. These 63 phases apply specifically to the 3840×2160
// neural output and a 3024×1701 viewport. Never sample the black bars.
static float reduceLuma(texture2d<float> image, float2 uv) {
    constexpr sampler point(coord::pixel, address::clamp_to_edge, filter::nearest);
    const float2 p = uv * float2(image.get_width(), image.get_height()) - 0.5f;
    const float2 base = floor(p);
    const uint2 phase = min(uint2(fract(p) * 63.f), uint2(62));
    float value = 0.f, lo = 1.f, hi = 0.f;
    #pragma clang loop unroll(full)
    for (int y = 0; y < 6; ++y) {
        float row = 0.f;
        #pragma clang loop unroll(full)
        for (int x = 0; x < 6; ++x) {
            float sample = image.sample(point, base + float2(x, y) - 1.5f).r;
            row += sample * taps[phase.x][x];
            if (x >= 2 && x <= 3 && y >= 2 && y <= 3) {
                lo = min(lo, sample);
                hi = max(hi, sample);
            }
        }
        value += row * taps[phase.y][y];
    }
    return clamp(value, lo, hi);
}

// Preserve bilinear interpolation on flat regions. Across an edge, prefer
// neighboring chroma samples whose collocated reconstructed luma agrees.
static float2 guideChroma(texture2d<float> luma, texture2d<float> chroma, float2 uv, float2 siting) {
    constexpr sampler linear(coord::normalized, address::clamp_to_edge, filter::linear);
    constexpr sampler point(coord::pixel, address::clamp_to_edge, filter::nearest);
    float2 size = float2(chroma.get_width(), chroma.get_height());
    float2 p = (uv + siting) * size - .5f;
    float2 f = fract(p);
    float center = luma.sample(linear, uv).r;
    float3 sum = 0;
    #pragma clang loop unroll(full)
    for (uint i = 0; i < 4; ++i) {
        float2 offset = float2(i & 1, i >> 1);
        float2 at = clamp(floor(p) + offset + .5f, float2(.5f), size - .5f);
        float2 weight = 1.f - abs(f - offset);
        float dy = (luma.sample(linear, at / size - siting).r - center) * 10.f;
        float w = weight.x * weight.y / (1.f + dy * dy);
        sum += float3(chroma.sample(point, at).rg, 1) * w;
    }
    return sum.xy / sum.z;
}
