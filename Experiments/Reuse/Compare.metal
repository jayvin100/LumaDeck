#include <metal_stdlib>
using namespace metal;

// Read one 2x2 luma block and its UV pair per thread. Keep FP32 for UNORM16
// reads so even differences in the six low storage bits survive comparison.
kernel void compare420(texture2d<float, access::read> y0 [[texture(0)]],
                       texture2d<float, access::read> c0 [[texture(1)]],
                       texture2d<float, access::read> y1 [[texture(2)]],
                       texture2d<float, access::read> c1 [[texture(3)]],
                       device atomic_uint *changed [[buffer(0)]],
                       uint2 uv [[thread_position_in_grid]],
                       uint lane [[thread_index_in_simdgroup]]) {
    bool different = any(c0.read(uv).rg != c1.read(uv).rg);
    for (uint j = 0; j < 2; ++j) {
        for (uint i = 0; i < 2; ++i) {
            uint2 p = uv * 2 + uint2(i, j);
            different |= y0.read(p).r != y1.read(p).r;
        }
    }
    if (simd_any(different) && lane == 0)
        atomic_store_explicit(changed, 1u, memory_order_relaxed);
}
