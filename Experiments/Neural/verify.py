"""Evaluate original GLSL taps with scalar arithmetic, independently of Metal tiling."""
import argparse
import math
import re
import struct
from pathlib import Path

parser = argparse.ArgumentParser()
parser.add_argument('channels', type=int, choices=(8, 16))
parser.add_argument('output', type=Path)
parser.add_argument('pattern', nargs='?', default='texture',
                    choices=('texture', 'ramp', 'impulse', 'checker', 'flat8'))
args = parser.parse_args()
w, h = 19, 13
shader = (Path(__file__).parent / 'Models' / f'FSRCNNX_x2_{args.channels}-0-4-1.glsl').read_text()


def sample(x, y):
    if args.pattern == 'flat8':
        return fp16(127 / 255)
    if args.pattern == 'ramp':
        return (64 + x * 876 // (w - 1)) / 1024
    if args.pattern == 'impulse':
        return (940 if (x, y) in [(0, 0), (w // 2, h // 2)] else 64) / 1024
    if args.pattern == 'checker':
        return (64 if (x + y) % 2 else 940) / 1024
    return (64 + (53*x + 13*y + 7*x*y) % 877) / 1024


def coeffs(s):
    return list(map(float, s.split(',')))


def fp16(value):
    return struct.unpack('e', struct.pack('e', value))[0]


textures = {'LUMA': [[sample(x, y)] for y in range(h) for x in range(w)]}

for block in shader.split('//!HOOK LUMA')[1:-1]:
    save = re.search(r'//!SAVE (\w+)', block)[1]
    bias = coeffs(re.search(r'vec4 res = vec4\((.*?)\);', block)[1])
    prelu = re.search(r'\+ vec4\((.*?)\) \* min', block)
    slopes = coeffs(prelu[1]) if prelu else [1]*4
    result = [bias[:] for _ in range(w*h)]
    for term in re.findall(r'res \+= (.*?);', block):
        name = re.search(r'(\w+)_texOff', term)[1]
        offset = re.search(r'vec2\((-?\d+),(-?\d+)\)', term)
        dx, dy = map(int, offset.groups()) if offset else (0, 0)
        matrix = re.search(r'^(?:vec4|mat4(?:x4)?)\((.*?)\) \*', term)
        weights = coeffs(matrix[1]) if matrix else [int(i % 5 == 0) for i in range(16)]
        for i, acc in enumerate(result):
            row = min(h-1, max(0, i//w + dy))
            col = min(w-1, max(0, i%w + dx))
            for c, v in enumerate(textures[name][row*w + col]):
                for j in range(4):
                    acc[j] += weights[4*c+j]*v
    textures[save] = [[fp16(v if v >= 0 else v*s) for v, s in zip(px, slopes)] for px in result]

ref = [textures['SUBCONV1'][y//2*w + x//2][(x%2)*2 + y%2]
       for y in range(h*2) for x in range(w*2)]
actual = struct.unpack(f'{len(ref)}e', args.output.read_bytes())
errors = [abs(a-b) for a, b in zip(ref, actual)]
rmse = math.sqrt(sum(e*e for e in errors)/len(ref))
print(f'{args.output.name} vs fp64 CPU with fp16 textures, RMSE={rmse:.6f}, max={max(errors):.6f}')
if not (rmse < 0.003 and max(errors) < 0.015):
    raise SystemExit('Excessive deviation from reference')
