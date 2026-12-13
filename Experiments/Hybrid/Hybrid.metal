// Offline policy and reconstruction. Appended after the unchanged generated
// FSRCNNX x2 16-0-4-1 shader, © 2017–2021 igv, LGPL-3.0-or-later.
#include <metal_stdlib>
using namespace metal;

constant uint changed = 1, fastMotion = 2, slowMotion = 4;
constant uint weightMask = 7, inMotion = 8, refresh = 16;
// The generated kernels consume bits 0 (layer 5) and 1 (layers 0–4).
constant uint neural = 1, scratch = 2, cubic = 4;

// Each full 16x8 group snapshots its own previous luma before overwriting it.
// No reads of history in neighboring groups, even during the one-pixel search.
kernel void hybridDetect(texture2d<float, access::read> src [[texture(0)]],
                         device float *previous [[buffer(1)]],
                         device uint *observation [[buffer(2)]],
                         device atomic_uint *anyChange [[buffer(3)]],
                         constant uint4 &grid [[buffer(6)]],
                         uint2 xy [[thread_position_in_grid]],
                         uint2 tile [[threadgroup_position_in_grid]],
                         uint lane [[thread_index_in_threadgroup]]) {
    threadgroup float2 pair[128]; // old, new
    threadgroup float4 stats[128], shifts[128];
    uint2 size = uint2(src.get_width(), src.get_height());
    bool valid = all(xy < size);
    float now = 0, old = 0;
    if (valid) {
        uint i = xy.y * size.x + xy.x;
        now = src.read(xy).r;
        old = grid.z ? now : previous[i];
        previous[i] = now;
    }
    pair[lane] = float2(old, now);
    threadgroup_barrier(mem_flags::mem_threadgroup);

    float delta = abs(now - old);
    uint l = xy.x % 16 ? lane - 1 : lane;
    uint r = xy.x % 16 < 15 && xy.x + 1 < size.x ? lane + 1 : lane;
    uint t = xy.y % 8 ? lane - 16 : lane;
    uint b = xy.y % 8 < 7 && xy.y + 1 < size.y ? lane + 16 : lane;
    // Protect persistent high-contrast pairs such as strokes over a moving scene.
    const float tolerance = 3.0f / 1024;
    bool stableEdge = delta <= tolerance &&
        ((abs(pair[l].y - now) > 0.10f && abs(pair[l].x - pair[l].y) <= tolerance) ||
         (abs(pair[t].y - now) > 0.10f && abs(pair[t].x - pair[t].y) <= tolerance));
    stats[lane] = float4(delta, delta > 0.02f ? 1 : 0, stableEdge ? 1 : 0, valid ? 1 : 0);
    shifts[lane] = valid ? abs(now - float4(pair[l].x, pair[r].x, pair[t].x, pair[b].x)) : float4(0);
    for (uint step = 64; step; step >>= 1) {
        threadgroup_barrier(mem_flags::mem_threadgroup);
        if (lane < step) {
            stats[lane] += stats[lane + step];
            shifts[lane] += shifts[lane + step];
        }
    }
    if (lane == 0) {
        float4 s = stats[0], cost = shifts[0];
        float best = min(min(cost.x, cost.y), min(cost.z, cost.w));
        bool protect = s.z >= 3 || best <= 0.20f * s.x;
        bool fast = !protect && s.x > 0.045f * s.w && s.y > 0.30f * s.w;
        bool slow = protect || s.x < 0.018f * s.w || s.y < 0.12f * s.w;
        uint dirty = (grid.z || s.x > 0) ? changed : 0;
        observation[tile.y * grid.x + tile.x] = dirty | (fast ? fastMotion : slow ? slowMotion : 0);
        if (dirty) atomic_store_explicit(anyChange, 1u, memory_order_relaxed);
    }
}

// Latch a motion decision through the dead band and advance by one quarter
// on each distinct input. A whole-picture repeat freezes even a partial fade.
kernel void hybridDecide(const device uint *observation [[buffer(2)]],
                         device atomic_uint *anyChange [[buffer(3)]],
                         device uint *state [[buffer(4)]],
                         constant uint4 &grid [[buffer(6)]],
                         uint2 tile [[thread_position_in_grid]]) {
    uint i = tile.y * grid.x + tile.x;
    uint prev = grid.z ? 4u : state[i];
    uint weight = prev & weightMask, vote = observation[i];
    bool moving = (prev & inMotion) != 0;
    if (!grid.z && atomic_load_explicit(anyChange, memory_order_relaxed)) {
        if (vote & fastMotion) moving = true;
        if (vote & slowMotion) moving = false;
        weight = moving ? max(1u, weight) - 1u : min(4u, weight + 1u);
    }
    bool update = (vote & changed) || weight != (prev & weightMask);
    state[i] = weight | (moving ? inMotion : 0u) | (update ? refresh : 0u);
}

// Seven pixels of source reach and two pixels of feather both fit inside
// one tile in each direction. Include changes of weight even on static luma.
kernel void hybridPlan(const device uint *state [[buffer(4)]],
                       device uint *plan [[buffer(5)]],
                       constant uint4 &grid [[buffer(6)]],
                       uint2 tile [[thread_position_in_grid]]) {
    uint paths = 0, update = 0;
    for (int y = -1; y <= 1; ++y) {
        for (int x = -1; x <= 1; ++x) {
            uint2 p = uint2(int2(tile) + int2(x, y));
            if (!all(p < grid.xy)) continue;
            uint value = state[p.y * grid.x + p.x];
            update |= value & refresh;
            if ((value & weightMask) > 0) paths |= neural;
            if ((value & weightMask) < 4) paths |= cubic;
        }
    }
    plan[tile.y * grid.x + tile.x] = update ? paths : 0;
}

// Rebuild all upstream features within five pixels of every requested neural
// output. The ping-pong surfaces do not cache valid values between encodes.
kernel void hybridExpand(device uint *work [[buffer(0)]],
                         device atomic_uint *anyChange [[buffer(3)]],
                         const device uint *plan [[buffer(5)]],
                         constant uint4 &grid [[buffer(6)]],
                         uint2 tile [[thread_position_in_grid]]) {
    uint i = tile.y * grid.x + tile.x;
    if (!i) atomic_store_explicit(anyChange, 0u, memory_order_relaxed);
    uint paths = plan[i];
    for (int y = -1; y <= 1; ++y) {
        for (int x = -1; x <= 1; ++x) {
            uint2 p = uint2(int2(tile) + int2(x, y));
            if (all(p < grid.xy) && (plan[p.y * grid.x + p.x] & neural)) paths |= scratch;
        }
    }
    // Only the separate correctness check enables dense recomputation.
    work[i] = grid.w ? neural | scratch | cubic : paths;
}

static float hybridWeight(const device uint *state, uint2 grid, uint2 tile, float2 point) {
    float2 center = float2(tile) * float2(16, 8) + float2(8, 4);
    float2 d = point - center;
    int2 offset = int2(d.x < 0 ? -1 : 1, d.y < 0 ? -1 : 1);
    uint2 other = uint2(clamp(int2(tile) + offset, int2(0), int2(grid) - int2(1)));
    float2 f = smoothstep(float2(-2), float2(2), abs(d) - float2(8, 4));
    float a = state[tile.y * grid.x + tile.x] & weightMask;
    float b = state[tile.y * grid.x + other.x] & weightMask;
    float c = state[other.y * grid.x + tile.x] & weightMask;
    float e = state[other.y * grid.x + other.x] & weightMask;
    return 0.25f * mix(mix(a, b, f.x), mix(c, e, f.x), f.y);
}

// Two quarter-phase Catmull-Rom samples per axis. Share 25 taps across the
// four outputs and constrain each phase to its own enclosing 2x2 extrema.
kernel void hybridResolve(texture2d<float, access::sample> src [[texture(0)]],
                          texture2d<half, access::read> model [[texture(1)]],
                          texture2d<half, access::write> dst [[texture(2)]],
                          const device uint *work [[buffer(0)]],
                          const device uint *state [[buffer(4)]],
                          constant uint4 &grid [[buffer(6)]],
                          uint2 xy [[thread_position_in_grid]]) {
    uint2 tile = xy / uint2(16, 8);
    uint paths = work[tile.y * grid.x + tile.x];
    if (!(paths & (neural | cubic))) return;
    float2 value[2];
    if (paths & cubic) {
        float2 row[5], lo[3], hi[3];
        #pragma clang loop unroll(full)
        for (int y = 0; y < 5; ++y) {
            float2 p = float2(xy) + float2(0.5f, y - 1.5f);
            float a = src.sample(edge, p - float2(2, 0)).r;
            float b = src.sample(edge, p - float2(1, 0)).r;
            float c = src.sample(edge, p).r;
            float d = src.sample(edge, p + float2(1, 0)).r;
            float e = src.sample(edge, p + float2(2, 0)).r;
            row[y] = (-3.0f * float2(a, e) + 29.0f * float2(b, d) + 111 * c - 9.0f * float2(d, b)) / 128.0f;
            if (y >= 1 && y <= 3) {
                lo[y-1] = min(float2(b, d), float2(c));
                hi[y-1] = max(float2(b, d), float2(c));
            }
        }
        value[0] = (-3.0f * row[0] + 29.0f * row[1] + 111.0f * row[2] - 9.0f * row[3]) / 128.0f;
        value[1] = (-3.0f * row[4] + 29.0f * row[3] + 111.0f * row[2] - 9.0f * row[1]) / 128.0f;
        for (int y = 0; y < 2; ++y)
            value[y] = clamp(value[y], min(lo[y], lo[y+1]), max(hi[y], hi[y+1]));
    }
    for (uint y = 0; y < 2; ++y) {
        for (uint x = 0; x < 2; ++x) {
            uint2 q = 2u * xy + uint2(x, y);
            half result;
            if (!(paths & cubic)) result = model.read(q).r;
            else if (!(paths & neural)) result = half(value[y][x]);
            else {
                float w = hybridWeight(state, grid.xy, tile, (float2(q) + 0.5f) * 0.5f);
                float n = float(model.read(q).r);
                result = half(w == 1 ? n : mix(value[y][x], n, w));
            }
            dst.write(half4(result), q);
        }
    }
}
