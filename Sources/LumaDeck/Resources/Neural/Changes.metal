#include <metal_stdlib>
using namespace metal;

// Recover each normalized code before the model's half conversion. R16
// maps to its original code and R8 maps to code * 257 without collisions.
// Every group is 16x8, including padded edges. No CPU readback or hash collisions.
kernel void compareLuma(texture2d<float, access::read> src [[texture(0)]],
                        device ushort *previous [[buffer(0)]],
                        device uint *dirty [[buffer(1)]],
                        constant uint4 &grid [[buffer(2)]],
                        uint2 xy [[thread_position_in_grid]],
                        uint2 tile [[threadgroup_position_in_grid]],
                        uint local [[thread_index_in_threadgroup]]) {
    threadgroup atomic_uint changed;
    if (local == 0) atomic_store_explicit(&changed, 0u, memory_order_relaxed);
    threadgroup_barrier(mem_flags::mem_threadgroup);
    bool different = grid.z != 0;
    if (xy.x < src.get_width() && xy.y < src.get_height()) {
        uint i = xy.y * src.get_width() + xy.x;
        ushort y = ushort(rint(src.read(xy).r * 65535.0f));
        different = different || y != previous[i];
        previous[i] = y;
    }
    if (simd_any(different) && simd_is_first())
        atomic_store_explicit(&changed, 1u, memory_order_relaxed);
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (local == 0)
        dirty[tile.y * grid.x + tile.x] = atomic_load_explicit(&changed, memory_order_relaxed);
}

// Direct convolution needs seven source pixels around each output. For
// transform kernels, rounding can couple the entire N×N mapping block.
// From an aligned output tile, reconstruction first reaches one extra pixel,
// then each of four mappings reaches N more. Extraction adds another two.
// Rebuild scratch from the expanded output tiles, never from stale ping/pong.
#ifndef LD_TRANSFORM
#define LD_TRANSFORM 1
#endif
kernel void expandChanges(device uint *work [[buffer(0)]],
                          const device uint *dirty [[buffer(1)]],
                          constant uint4 &grid [[buffer(2)]],
                          uint2 tile [[thread_position_in_grid]]) {
    uint bits = 0;
    constexpr int reach = 4 * LD_TRANSFORM + 1;
    constexpr int finalX = (reach + 2 + 15) / 16, finalY = (reach + 2 + 7) / 8;
    constexpr int scratchX = finalX + (reach + 15) / 16, scratchY = finalY + (reach + 7) / 8;
    for (int y = -scratchY; y <= scratchY; ++y) {
        for (int x = -scratchX; x <= scratchX; ++x) {
            uint2 p = uint2(int2(tile) + int2(x, y));
            if (all(p < grid.xy) && dirty[p.y * grid.x + p.x])
                bits |= (abs(x) <= finalX && abs(y) <= finalY) ? 3u : 2u;
        }
    }
    work[tile.y * grid.x + tile.x] = bits;
}
