"""Offline F(4x4, 3x3) experiment. Uses the same weights and layer signatures."""
import argparse
import re
import subprocess
import sys
import generate as base

G = ((1/4, 0, 0), (-1/6, -1/6, -1/6), (-1/6, 1/6, -1/6),
     (1/24, 1/12, 1/6), (1/24, -1/12, 1/6), (0, 0, 1))
BT = ((4, 0, -5, 0, 1, 0), (0, -4, -4, 1, 1, 0), (0, 4, -4, -1, 1, 0),
      (0, -2, -1, 2, 1, 0), (0, 2, -1, -2, 1, 0), (0, 4, 0, -5, 0, 1))
AT = ((1, 1, 1, 1, 1, 0), (0, 1, -1, 2, -2, 0),
      (0, 1, 1, 4, 4, 0), (0, 1, -1, 8, -8, 1))

def validate():
    for x in range(4):
        for k in range(3):
            for i in range(6):
                v = sum(AT[x][j] * G[j][k] * BT[j][i] for j in range(6))
                assert abs(v - int(i == x + k)) < 1e-12
    base.G = G

def dot(row, names):
    return " + ".join(f"({v}.0f * {name})" for v, name in zip(row, names) if v)

def emit(step, layers, scalar, original):
    for tag, pattern in [('bias', r'vec4 res = vec4\((.*?)\);'),
                         ('slope', r'\+ vec4\((.*?)\) \* min')]:
        print(f'constant float4 {tag}{step}[] = {{')
        for layer in layers:
            print(' ' + base.vector(map(float, re.search(pattern, layer)[1].split(','))) + ',')
        print('};')
    print(f'constant {scalar}4x4 weights{step}[] = {{')
    for layer in layers:
        for tap in base.transform(layer):
            columns = [base.vector(tap[i:i+4], scalar) for i in range(0, 16, 4)]
            print(f' {scalar}4x4(' + ','.join(columns) + '),')
    print('};')
    print(f'kernel void layer{step}(texture2d_array<half, access::sample> src [[texture(0)]],')
    print(' texture2d_array<half, access::write> dst [[texture(1)]],')
    if step == 4:
        print(' texture2d_array<half, access::read> skip [[texture(2)]],')
    print("""#ifdef LD_SELECTIVE
 const device uint *work [[buffer(0)]],
#endif
 uint2 xy [[thread_position_in_grid]], uint2 tid [[thread_position_in_threadgroup]]) {
 const uint2 origin = xy - tid;
 const uint2 size(src.get_width(), src.get_height());
#ifdef LD_SELECTIVE
 if (!(work[origin.y / 8 * ((size.x + 15) / 16) + origin.x / 16] & 2u)) return;
#endif
 const uint2 extent = min(uint2(16,8), size - origin);
 const uint index = tid.y * extent.x + tid.x;
 const uint stride = extent.x * extent.y;
 threadgroup half4 patch[6][6][4][8];
 threadgroup float4 rows[6][4][4][8];
 for (uint job = index; job < 32; job += stride) {
   const uint tile = job & 7;
   const uint c = job / 8;
   const uint2 start = origin + uint2(tile%4, tile/4)*4;
   const float2 uv = float2(start) - 0.5f;""")
    for y in range(6):
        for x in range(6):
            print(f"   float4 d{y}{x} = float4(src.sample(edge, uv + float2({x},{y}), c));")
        for x, coeff in enumerate(BT):
            print(f"   float4 a{y}{x} = {dot(coeff,[f'd{y}{i}' for i in range(6)])};")
    for y, coeff in enumerate(BT):
        for x in range(6):
            print(f"   patch[{y}][{x}][c][tile] = half4({dot(coeff,[f'a{i}{x}' for i in range(6)])});")
    print(""" }
 threadgroup_barrier(mem_flags::mem_threadgroup);
 for (uint job = index; job < 192; job += stride) {
   const uint tile = job & 7, c = (job / 8) % 4, y = job / 32;
   const uint offset = c * 144 + y * 24;""")
    for x in range(6):
        terms = [f'weights{step}[offset+{4*x+i}] * {scalar}4(patch[y][{x}][{i}][tile])' for i in range(4)]
        print(f"   float4 m{x} = float4({' + '.join(terms)});")
    for x, coeff in enumerate(AT):
        print(f"   rows[y][{x}][c][tile] = {dot(coeff,[f'm{i}' for i in range(6)])};")
    print(""" }
 threadgroup_barrier(mem_flags::mem_threadgroup);
 const uint tile = tid.y / 4 * 4 + tid.x / 4;
 const uint x = tid.x % 4, y = tid.y % 4;
 using V = half4; using M = half4x4;""")
    for c in range(4):
        print(f" float4 sum{c} = bias{step}[{c}];")
        for y, coeff in enumerate(AT):
            line = dot(coeff,[f'rows[{i}][x][{c}][tile]' for i in range(6)])
            print(f" if (y == {y}) sum{c} += {line};")
        print(f" V m{c} = half4(max(sum{c}, 0.0f) + slope{step}[{c}] * min(sum{c}, 0.0f));")
        if step != 4:
            print(f" dst.write(m{c}, xy, {c});")
    if step == 4:
        start = original.index('  V r0 =', original.index('kernel void layer4('))
        print(original[start:original.index('\n}', start)])
    print("}")

if __name__ == "__main__":
    args = argparse.ArgumentParser()
    args.add_argument("--float", action="store_true")
    options = args.parse_args()
    validate()
    original = subprocess.check_output([sys.executable, str(base.NEURAL/'generate.py'), '16'], text=True)
    layers = (base.NEURAL/'Models/FSRCNNX_x2_16-0-4-1.glsl').read_text().split('//!HOOK LUMA')[1:]
    print(original[:original.index("kernel void layer1(")])
    print("// 2026-12-13 LumaDeck F(4,3) mapping adaptation. LGPL-3.0-or-later.")
    print("#define LD_TRANSFORM 4")
    for step in range(1, 5):
        emit(step, layers[step*4:step*4+4], 'float' if options.float else 'half', original)
    print(original[original.index('kernel void layer5('):], end='')
