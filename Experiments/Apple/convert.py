"""Build an FSRCNNX Core ML neural network from the pinned LGPL GLSL.

Only the protobuf wire types needed below are used. Field numbers and tensor
layout follow apple/coremltools 9.0, mlmodel/format/{Model,FeatureTypes,
NeuralNetwork}.proto. No conversion runtime or Python packages are required.
"""

import argparse
from pathlib import Path
import re
import struct


def unsigned(number):
    data = bytearray()
    while number >= 128:
        data.append((number & 127) | 128)
        number >>= 7
    data.append(number)
    return bytes(data)


def field(tag, value):
    if isinstance(value, int):
        return unsigned(tag << 3) + unsigned(value)
    if isinstance(value, str):
        value = value.encode("utf-8")
    return unsigned((tag << 3) | 2) + unsigned(len(value)) + value


def numbers(csv):
    return [float(v) for v in csv.split(",")]


def feature(name, width, height):
    # ModelDescription feature, multiArrayType, exact NCHW Float16 interface.
    array = b"".join(field(1, d) for d in (1, 1, height, width)) + field(2, 65552)
    return field(1, name) + field(3, field(5, array))


def taps(blocks, inputs, kernel, outputs):
    """Transpose GLSL column-major vec4/mat4 taps into OIHW weights."""
    weights = [None] * (outputs * inputs * kernel**2)
    biases, slopes = [], []
    for group, block in enumerate(blocks):
        biases.extend(numbers(re.search(r"vec4 res = vec4\((.*?)\);", block)[1]))
        if activation := re.search(r"\+ vec4\((.*?)\) \* min", block):
            slopes.extend(numbers(activation[1]))
        for raw, operand in re.findall(r"res \+= (?:vec4|mat4(?:x4)?)\((.*?)\) \* (.*);", block):
            dx, dy = (0, 0)
            if offset := re.search(r"vec2\((-?\d+),(-?\d+)\)", operand):
                dx, dy = map(int, offset.groups())
            start = 0 if inputs == 1 else (int(operand.split("_")[0][-1]) - 1) * 4
            for index, weight in enumerate(numbers(raw)):
                out_channel = 4 * group + index % 4
                in_channel = start + index // 4
                # The shader's shuffle is x-major, whereas depth-to-space is y-major.
                if outputs == 4:
                    out_channel = (0, 2, 1, 3)[out_channel]
                pos = ((out_channel * inputs + in_channel) * kernel + dy + kernel // 2)
                pos = pos * kernel + dx + kernel // 2
                if weights[pos] is not None:
                    raise ValueError("overlapping convolution taps")
                weights[pos] = weight
    if outputs == 4:
        biases[1], biases[2] = biases[2], biases[1]
    if None in weights or len(biases) != outputs or len(slopes) not in (0, outputs):
        raise ValueError("incomplete convolution")
    return weights, biases, slopes


def convert(channels, width, height, precision):
    model = Path(__file__).resolve().parent.parent / "Neural" / "Models"
    source = (model / f"FSRCNNX_x2_{channels}-0-4-1.glsl").read_text()
    license_text, *blocks = source.split("//!HOOK LUMA")
    groups = channels // 4
    if len(blocks) != 6 * groups + 2:
        raise ValueError("unexpected FSRCNNX topology")

    def weight_params(values):
        if precision == "fp16":
            return field(2, struct.pack(f"<{len(values)}e", *values))
        return field(1, struct.pack(f"<{len(values)}f", *values))

    layers = []
    current = "luma"

    def layer(name, kind, params, skip=None):
        nonlocal current
        sources = field(2, current)
        if skip:
            sources += field(2, skip)
        payload = field(1, name) + sources + field(3, name) + field(kind, params)
        layers.append(field(1, payload))
        current = name

    for step, kernel in enumerate((5, 3, 3, 3, 3, 1, 3)):
        inputs = 1 if step == 0 else channels
        outputs = 4 if step == 6 else channels
        hooks = blocks[step * groups:step * groups + outputs // 4]
        weights, bias, slopes = taps(hooks, inputs, kernel, outputs)
        if kernel > 1:
            # Replicate a halo before each valid convolution to emulate clamp-to-edge.
            sides = field(1, kernel // 2) + field(2, kernel // 2)
            layer(f"border{step}", 200, field(3, b"") + field(10, field(10, sides) * 2))
        conv = (field(1, outputs) + field(2, inputs) + field(20, kernel) * 2 +
                field(50, b"") + field(70, 1) + field(90, weight_params(weights)) +
                field(91, weight_params(bias)))
        layer(f"conv{step}", 100, conv)
        if step == 5:
            for i, block in enumerate(hooks):
                if f"res += FEATURE{i + 1}_texOff(0);" not in block:
                    raise ValueError("missing expected residual")
            layer("residual", 230, b"", skip="conv0")
        if slopes:
            layer(f"prelu{step}", 130, field(25, field(1, weight_params(slopes))))
    layer("upscaled", 345, field(1, 1) + field(2, 2))  # 2x depth-to-space
    metadata = (field(1, f"FSRCNNX x2 {channels} channels, {precision} weights") +
                field(3, "igv") + field(4, license_text + "Adapted to Core ML by LumaDeck on 2026-12-13."))
    description = (field(1, feature("luma", width, height)) +
                   field(10, feature("upscaled", width * 2, height * 2)) +
                   field(100, metadata))
    network = b"".join(layers) + field(5, 1)  # EXACT_ARRAY_MAPPING
    return field(1, 7) + field(2, description) + field(500, network)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("channels", type=int, choices=[8, 16])
    parser.add_argument("destination", type=Path)
    parser.add_argument("--full", action="store_true")
    parser.add_argument("--weights", choices=["fp16", "fp32"], default="fp16")
    args = parser.parse_args()
    w, h = (1920, 1080) if args.full else (19, 13)
    args.destination.write_bytes(convert(args.channels, w, h, args.weights))
