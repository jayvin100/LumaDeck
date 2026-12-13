"""Offline FSRCNNX-16 variant. Output a standalone Metal source file to stdout."""
import argparse
from pathlib import Path
import re
import subprocess
import sys

NEURAL = Path(__file__).resolve().parents[1] / 'Neural'
G = ((1, 0, 0), (.5, .5, .5), (.5, -.5, .5), (0, 0, 1))
BT = ((1, 0, -1, 0), (0, 1, 1, 0), (0, -1, 1, 0), (0, 1, 0, -1))
AT = ((1, 1, 1, 0), (0, 1, -1, -1))


def check_transform():
    # Verify all scalar tap/input impulse pairs before emitting the tensor product.
    for x in range(2):
        for k in range(3):
            for d in range(4):
                assert sum(AT[x][j] * G[j][k] * BT[j][d] for j in range(4)) == int(d == x + k)


def weights(block):
    # The innermost 16 values are GLSL mat4 columns (input channel first).
    values = {}
    taps = re.findall(r'res \+= mat4\((.*?)\) \* (\w+)_texOff\(vec2\((-?\d+),(-?\d+)\)\);', block)
    for matrix, name, x, y in taps:
        index = int(name[-1]) - 1, int(y) + 1, int(x) + 1
        values[index] = list(map(float, matrix.split(',')))
        assert len(values[index]) == 16
    assert len(values) == len(taps) == 36
    return values


def transform(block):
    w = weights(block)
    for row in G:
        for col in G:
            for group in range(4):
                yield [sum(row[y] * col[x] * w[group, y, x][i]
                           for x in range(3) for y in range(3)) for i in range(16)]


def vector(values, scalar='float'):
    suffix = 'f' if scalar == 'float' else 'h'
    return scalar + '4(' + ','.join(f'{v:.11e}{suffix}' for v in values) + ')'


def table(step, blocks, scalar):
    for tag, regex in [('bias', r'vec4 res = vec4\((.*?)\);'),
                       ('slope', r'\+ vec4\((.*?)\) \* min')]:
        print(f'constant float4 {tag}{step}[4] = {{')
        for block in blocks:
            print('  ' + vector(map(float, re.search(regex, block)[1].split(','))) + ',')
        print('};')
    print(f'constant {scalar}4x4 weights{step}[256] = {{')
    for block in blocks:
        for taps in transform(block):
            cols = [vector(taps[i:i+4], scalar) for i in range(0, 16, 4)]
            print(f'  {scalar}4x4(' + ','.join(cols) + '),')
    print('};')


# A full 16x8 group has four SIMD groups of 32 lanes on the target Mac.
# Every SIMD group uses one output slice and all 32 independent 2x2 tiles.
TASK = """  for (uint job = lane; job < 128; job += stride) {
    const uint tile = job & 31;
    const uint slice = job >> 5;
    const uint2 base = origin + uint2((tile & 7) * 2, (tile >> 3) * 2);
    if (any(base >= size)) continue;"""


def emit_transform():
    # B^T d B. Half is the on-chip storage format, FP32 handles differences.
    print(TASK)
    print('    const float2 uv = float2(base) - 0.5f;')
    for y in range(4):
        for x in range(4):
            print(f'    float4 d{y}{x} = float4(src.sample(edge, uv + float2({x},{y}), slice));')
        for x, row in enumerate(BT):
            print(f'    float4 h{y}{x} = ' + combine(row, [f'd{y}{i}' for i in range(4)]) + ';')
    for y, row in enumerate(BT):
        for x in range(4):
            expr = combine(row, [f'h{i}{x}' for i in range(4)])
            print(f'    patch[{4*y+x}][slice][tile] = half4({expr});')
    print('  }\n  threadgroup_barrier(mem_flags::mem_threadgroup);')


def combine(signs, names):
    return ' '.join(('+' if s == 1 else '-') + ' ' + n
                    for s, n in zip(signs, names) if s).lstrip('+ ')


def emit_convolution(step, scalar):
    print(TASK)
    # Multiply each point across all 16 input channels. Keep the inverse
    # transform in float to avoid compounding cancellation error.
    for y in range(4):
        for x in range(4):
            p = y * 4 + x
            terms = [f'weights{step}[slice * 64 + {p*4+i}] * {scalar}4(patch[{p}][{i}][tile])'
                     for i in range(4)]
            print(f'    float4 m{y}{x} = float4(' + ' + '.join(terms) + ');')
        for x, row in enumerate(AT):
            print(f'    float4 a{y}{x} = ' + combine(row, [f'm{y}{i}' for i in range(4)]) + ';')
    for y, row in enumerate(AT):
        for x in range(2):
            name = f'o{y}{x}'
            expr = combine(row, [f'a{i}{x}' for i in range(4)])
            print(f'    float4 {name} = {expr} + bias{step}[slice];')
            print(f'    {name} = max({name}, 0.0f) + slope{step}[slice] * min({name}, 0.0f);')
            if step == 4:
                print(f'    mapped[{y*2+x}][slice][tile] = half4({name});')
            else:
                dst = f'base + uint2({x},{y})'
                print(f'    if (all({dst} < size)) dst.write(half4({name}), {dst}, slice);')
    print('  }')


def emit_layer(step, blocks, scalar, original):
    table(step, blocks, scalar)
    print(f'kernel void layer{step}(texture2d_array<half, access::sample> src [[texture(0)]],')
    print('  texture2d_array<half, access::write> dst [[texture(1)]],')
    if step == 4:
        print('  texture2d_array<half, access::read> skip [[texture(2)]],')
    print("""#ifdef LD_SELECTIVE
  const device uint *work [[buffer(0)]],
#endif
  uint2 xy [[thread_position_in_grid]], uint2 localXY [[thread_position_in_threadgroup]]) {
#ifdef LD_SELECTIVE
  // Uniform across the entire group so no active lane misses a barrier.
  uint2 tileID = (xy - localXY) / uint2(16, 8);
  if (!(work[tileID.y * ((src.get_width() + 15) / 16) + tileID.x] & 2u)) return;
#endif
  // Host contract: non-uniform dispatchThreads, 16x8 groups. The final
  // short group still processes all four slices of every valid tile.
  const uint2 size(src.get_width(), src.get_height());
  const uint2 origin = xy - localXY;
  const uint2 extent = min(uint2(16,8), size - origin);
  const uint lane = localXY.y * extent.x + localXY.x;
  const uint stride = extent.x * extent.y;
  threadgroup half4 patch[16][4][32];""")
    if step == 4:
        print('  threadgroup half4 mapped[4][4][32];')
    emit_transform()
    emit_convolution(step, scalar)
    if step == 4:
        print("""  threadgroup_barrier(mem_flags::mem_threadgroup);
  const uint pixelIndex = (localXY.y & 1) * 2 + (localXY.x & 1);
  const uint tileIndex = (localXY.y >> 1) * 8 + (localXY.x >> 1);
  using V = half4; using M = half4x4;""")
        for i in range(4):
            print(f'  V m{i} = mapped[pixelIndex][{i}][tileIndex];')
        # Keep the original pointwise residual weights, skip and PReLU.
        start = original.index('  V r0 =', original.index('kernel void layer4('))
        print(original[start:original.index('\n}', start)])
    print('}')


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('width', type=int, choices=(16,))
    parser.add_argument('--float', action='store_true', help='FP32 transformed weights and dot products')
    args = parser.parse_args()
    check_transform()
    # The production generator validates the GLSL digest. Reuse its original
    # license header, extraction, pointwise residual and 2x reconstruction.
    original = subprocess.check_output([sys.executable, str(NEURAL / 'generate.py'), '16'], text=True)
    blocks = (NEURAL / 'Models' / 'FSRCNNX_x2_16-0-4-1.glsl').read_text().split('//!HOOK LUMA')[1:]
    assert len(blocks) == 26
    print(original[:original.index('kernel void layer1(')])
    print('// 2026-12-13 LumaDeck Winograd F(2,3) mapping adaptation. LGPL-3.0-or-later.')
    print('#define LD_TRANSFORM 2')
    for step in range(1, 5):
        emit_layer(step, blocks[4*step:4*(step+1)], 'float' if args.float else 'half', original)
    print(original[original.index('kernel void layer5('):], end='')


if __name__ == '__main__':
    main()
