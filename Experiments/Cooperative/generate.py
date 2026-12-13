"""Emit an FSRCNNX-16 shader with cooperative mapping reads."""
import argparse
from pathlib import Path
import re
import subprocess
import sys

NEURAL = Path(__file__).resolve().parents[1] / 'Neural' / 'generate.py'
TAP = re.compile(r'V\(src\.sample\(edge, uv \+ float2\((-?\d+),(-?\d+)\), (\d+)\)\)')
POSITION = '  uint2 xy [[thread_position_in_grid]]) {'
UV = '  float2 uv = float2(xy) + 0.5f;'

# NeuralScaler uses dispatchThreads with 16x8 groups. Infer the actual
# number of participating lanes even for short right or bottom groups.
LOAD = """  const uint2 origin = xy - localXY;
  const uint2 extent = min(uint2(16, 8), uint2(src.get_width(), src.get_height()) - origin);
  const uint lane = localXY.y * extent.x + localXY.x;
  threadgroup half4 patch[4][180];
  for (uint i = lane; i < 180; i += extent.x * extent.y) {
    // The first texel in the halo is one pixel before the group's origin.
    const float2 uv = float2(origin) + float2(i % 18, i / 18) - 0.5f;
    patch[0][i] = src.sample(edge, uv, 0);
    patch[1][i] = src.sample(edge, uv, 1);
    patch[2][i] = src.sample(edge, uv, 2);
    patch[3][i] = src.sample(edge, uv, 3);
  }
  threadgroup_barrier(mem_flags::mem_threadgroup);
  const uint base = localXY.y * 18 + localXY.x;"""


def baseline():
    # This translator checks the original GLSL digest before extracting taps.
    return subprocess.check_output([sys.executable, str(NEURAL), '16'], text=True)


def tiled(kernel):
    offsets = set()

    def tile_read(match):
        x, y, channel = map(int, match.groups())
        offsets.add((x, y, channel))
        return f'V(patch[{channel}][base + {(y + 1) * 18 + x + 1}])'

    # Keep every original multiply, add, slope and residual in source order.
    if kernel.count(POSITION) != 1 or kernel.count(UV) != 1:
        raise ValueError('Unexpected mapping kernel signature')
    kernel = kernel.replace(POSITION, '  uint2 localXY [[thread_position_in_threadgroup]],\n' + POSITION)
    kernel, count = TAP.subn(tile_read, kernel)
    expected = {(x, y, c) for x in range(-1, 2) for y in range(-1, 2) for c in range(4)}
    if count != len(expected) or offsets != expected or 'src.sample' in kernel:
        raise ValueError('Expected exactly one 3x3 footprint per input slice')
    return kernel.replace(UV, LOAD)


def generate(source, selective=False):
    # Pipeline's Playback exact mode compiles this file twice. Use one
    # tiled arm and one independent direct arm in every comparison.
    starts = [source.index(f'kernel void layer{i}(') for i in range(1, 6)]
    mappings = [source[a:b] for a, b in zip(starts, starts[1:])]
    # The mask test is uniform for each 16×8 group, including cropped edges.
    # Every participating lane must reach the barrier or all must return.
    for kernel in mappings:
        if kernel.count('if (!(work[tile] & 2u)) return;') != 1:
            raise ValueError('Expected the group-wide selective mask')
    test = '#ifndef LD_SELECTIVE' if selective else '#ifdef LD_SELECTIVE'
    return (source[:starts[0]]
            + '// 2026-12-13 LumaDeck cooperative mapping adaptation. LGPL-3.0-or-later.\n'
            + test + '\n' + ''.join(mappings)
            + '#else\n' + ''.join(map(tiled, mappings))
            + '#endif\n' + source[starts[-1]:])


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--selective', action='store_true', help='Tile the masked arm against direct dense')
    sys.stdout.write(generate(baseline(), parser.parse_args().selective))
