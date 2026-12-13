"""Translate the bundled x2 FSRCNNX weights to six Metal dispatches."""
import argparse
import hashlib
import re
from pathlib import Path

parser = argparse.ArgumentParser()
parser.add_argument('width', type=int, choices=(8, 16))
parser.add_argument('--strips', action='store_true', help='Offline vertical-offset addressing for 16-channel strips')
precision = parser.add_mutually_exclusive_group()
precision.add_argument('--float', action='store_true', help='Use FP32 weights and arithmetic for all layers')
precision.add_argument('--half', action='store_true', help='Reproduce the original FP16 experiment')
args = parser.parse_args()
if args.strips and (args.width != 16 or args.half or args.float):
    parser.error('Strips use the native 16-channel mixed-precision model')
groups = args.width // 4
# Pin the exact original model, since tap extraction is specific to its GLSL.
digests = {
    8: 'e800dbc5c1c95185cc82216c597724533ff5f2880179f256eef600f03e8dc2ae',
    16: 'd5a24a271e5d9a3f7f7a053b150c460a44c25b3cf7f770857d57cc3a2e1c9965',
}
model = Path(__file__).parent / 'Models' / f'FSRCNNX_x2_{args.width}-0-4-1.glsl'
raw = model.read_bytes()
if hashlib.sha256(raw).hexdigest() != digests[args.width]:
    raise SystemExit(f'Unexpected GLSL model contents in {model}')
source = raw.decode('utf-8')
license_text, *passes = source.split('//!HOOK LUMA')
assert len(passes) == 6 * groups + 2
print(license_text)
print('// Adapted 2026-12-13 for LumaDeck as six fused Metal kernels, LGPL-3.0-or-later.')
print('#include <metal_stdlib>\nusing namespace metal;')
print('constexpr sampler edge(coord::pixel, address::clamp_to_edge, filter::nearest);')


def vector(values):
    return 'V(' + ','.join(v + ('f' if single else 'h') for v in values) + ')'


def matrix(values):
    if len(values) == 4:
        return vector(values)
    assert len(values) == 16
    return 'M(' + ','.join(vector(values[i:i+4]) for i in range(0, 16, 4)) + ')'


def layer(blocks, prefix, residual=False):
    # Evaluate all output channels for a single source pixel together. Keep
    # the x2 shuffle and the residual branch in registers in their consumers.
    for n, block in enumerate(blocks):
        bias = re.search(r'vec4 res = vec4\((.*?)\);', block)[1]
        print(f'  V {prefix}{n} = {vector(bias.split(","))};')
    products = []
    for block in blocks:
        taps = re.findall(r'res \+= (?:vec4|mat4(?:x4)?)\((.*?)\) \* (.*);', block)
        assert len(taps) == (25 if prefix == "f" else groups if residual else 9 * groups)
        products.append(taps)
    for tap, terms in enumerate(zip(*products)):
        _, name = terms[0]
        assert all(operand == name for _, operand in terms)
        if residual:
            read = f'm{tap}'
        else:
            x, y = re.search(r'texOff\(vec2\((-?\d+),(-?\d+)\)', name).groups()
            offset = f'uv + float2({x},{y})'
            if prefix == 'f':
                read = f'src.sample(edge, {offset}).r'
            else:
                channel = int(name.split('_')[0][-1]) - 1
                read = f'V(src.sample(edge, {offset}, {channel}))'
        print(f'  auto s{prefix}{tap} = {read};')
        for n, (weights, _) in enumerate(terms):
            print(f'  {prefix}{n} += {matrix(weights.split(","))} * s{prefix}{tap};')
    for n, block in enumerate(blocks):
        var = f'{prefix}{n}'
        if residual:
            assert f'res += FEATURE{n + 1}_texOff(0);' in block
            print(f'  {var} += V(skip.read(xy, {n}));')
        if prefix in ['m', 'r']:
            slope = re.search(r'\+ vec4\((.*?)\) \* min', block)[1]
            print(f'  {var} = max({var}, V(0)) + {vector(slope.split(","))} * min({var}, V(0));')


for step in range(6):
    src = 'texture2d' if step == 0 else 'texture2d_array'
    dst = 'texture2d' if step == 5 else 'texture2d_array'
    print(f'kernel void layer{step}({src}<half, access::sample> src [[texture(0)]],')
    print(f'  {dst}<half, access::write> dst [[texture(1)]],')
    if step == 4:
        print('  texture2d_array<half, access::read> skip [[texture(2)]],')
    if args.width == 16:
        print('#ifdef LD_SELECTIVE')
        print('  const device uint *work [[buffer(0)]],')
        print('#endif')
    if args.strips and step in (0, 5):
        print('  constant uint4 &strip [[buffer(1)]],')
    print('  uint2 xy [[thread_position_in_grid]]) {')
    if args.width == 16:
        print('#ifdef LD_SELECTIVE')
        print('  uint tile = (xy.y / 8) * ((src.get_width() + 15) / 16) + xy.x / 16;')
        print(f'  if (!(work[tile] & {1 if step == 5 else 2}u)) return;')
        print('#endif')
    # FP16 alone misses the existing numerical bound on a high-contrast
    # checkerboard with the 16-channel model. Keep the expensive mapping
    # passes in half, but use full precision for extraction and reconstruction.
    single = args.float or (not args.half and args.width == 16 and step in (0, 5))
    print('  using V = float4; using M = float4x4;' if single else
          '  using V = half4; using M = half4x4;')
    if args.strips and step in (0, 5):
        offset = 'x' if step == 0 else 'y'
        print(f'  float2 uv = float2(xy + uint2(0, strip.{offset})) + 0.5f;')
    else:
        print('  float2 uv = float2(xy) + 0.5f;')
    if step == 5:
        layer([passes[-2]], 'y')
        dest = '(xy + uint2(0, strip.z))' if args.strips else 'xy'
        for c in range(4):
            print(f'  dst.write(half4(y0[{c}]), {dest}*2 + uint2({c//2},{c%2}));')
    else:
        prefix = 'f' if step == 0 else 'm'
        layer(passes[step*groups:(step+1)*groups], prefix)
        if step == 4:
            prefix = 'r'
            layer(passes[5*groups:6*groups], prefix, residual=True)
        for n in range(groups):
            print(f'  dst.write(half4({prefix}{n}), xy, {n});')
    print('}')
