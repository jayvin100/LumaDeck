"""CPU checks of the generated taps, model preservation and short groups."""
import re
import unittest

from generate import LOAD, POSITION, UV, baseline, generate, tiled


class Cooperative(unittest.TestCase):
    def test_shader(self):
        original = baseline()
        shader = generate(original)
        self.assertEqual(generate(original, selective=True),
                         shader.replace('#ifdef LD_SELECTIVE\n' + 'kernel void layer1(',
                                        '#ifndef LD_SELECTIVE\n' + 'kernel void layer1('))
        begin = original.index('kernel void layer1(')
        end = original.index('kernel void layer5(')
        self.assertTrue(shader.startswith(original[:begin]))
        self.assertTrue(shader.endswith(original[end:]))
        self.assertIn('#ifdef LD_SELECTIVE\n' + original[begin:end] + '#else\n', shader)
        candidate = shader.split('#else\n', 1)[1].removesuffix('#endif\n' + original[end:])

        # Recover the original texture coordinates directly from each emitted
        # patch address, then check every instruction, coefficient and tap.
        def restore(match):
            channel, offset = map(int, match.groups())
            y, x = divmod(offset, 18)
            return f'V(src.sample(edge, uv + float2({x - 1},{y - 1}), {channel}))'

        restored, count = re.subn(r'V\(patch\[(\d+)\]\[base \+ (\d+)\]\)', restore, candidate)
        self.assertEqual(count, 4 * 36)
        self.assertEqual(restored.count(LOAD), 4)
        restored = restored.replace(LOAD, UV)
        restored = restored.replace('  uint2 localXY [[thread_position_in_threadgroup]],\n' + POSITION,
                                    POSITION)
        self.assertEqual(restored, original[begin:end])
        with self.assertRaises(ValueError):
            tiled(original[begin:original.index('kernel void layer2(')].replace('float2(-1,-1)', 'float2(0,0)', 1))

    def test_footprint(self):
        # Exercise every possible dispatchThreads size, first and last groups,
        # single-pixel extents and interior tiles. All four slices share indices.
        for w in range(1, 17):
            for h in range(1, 9):
                for ox, oy, width, height in [(0, 0, w, h), (16, 8, 16 + w, 8 + h),
                                              (16, 0, 16 + w, h), (0, 8, w, 8 + h),
                                              (16, 8, 64, 32)]:
                    nx, ny = min(16, width - ox), min(8, height - oy)

                    def sample(x, y):
                        return max(0, min(width - 1, x)), max(0, min(height - 1, y))

                    patch = [None] * 180
                    for y in range(ny):
                        for x in range(nx):
                            for i in range(y * nx + x, 180, nx * ny):
                                self.assertIsNone(patch[i])
                                patch[i] = sample(ox + i % 18 - 1, oy + i // 18 - 1)
                    self.assertNotIn(None, patch)
                    for y in range(ny):
                        for x in range(nx):
                            for dy in range(-1, 2):
                                for dx in range(-1, 2):
                                    k = y * 18 + x + 18 * (dy + 1) + dx + 1
                                    self.assertEqual(patch[k], sample(ox + x + dx, oy + y + dy))


if __name__ == '__main__':
    unittest.main()
