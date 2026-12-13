"""Offline distillation from synthetic Metal FSRCNNX pairs. Run from repo root."""
import argparse
import hashlib
from functools import partial
from pathlib import Path

import mlx.core as mx
import mlx.optimizers as optim
import numpy as np

OUT = Path(".build/packed")
SEED = 2448
DEPTH = 5
CROP = 16  # supervised sites per side, excluding the convolution halo


def load(i, ext, scale):
    path = Path(".build/tutor") / f"{i:03d}.{ext}"
    image = np.fromfile(path, "<f2").reshape(144 * scale, 256 * scale)
    if not np.isfinite(image).all():
        raise ValueError(f"Nonfinite sample in {path}")
    return image.astype(np.float32)


def pack(images, side):
    n, h, w = images.shape
    return images.reshape(n, h // side, side, w // side, side).transpose(
        0, 1, 3, 2, 4).reshape(n, h // side, w // side, side * side)


def initialize(rng):
    params = {}
    for layer, inputs in enumerate((4, 16, 16, 16, 16)):
        scale = [1, 1.4, 1.4, 1, 0.05][layer] / np.sqrt(9 * inputs)
        params[f"w{layer}"] = mx.array(
            rng.normal(0, scale, (16, 3, 3, inputs)).astype(np.float32))
        if 0 < layer < DEPTH - 1:
            params[f"b{layer}"] = mx.zeros((16,))
    return params


def centered(weight):
    return weight - weight.mean(axis=(1, 2, 3), keepdims=True)


def objective(params, x, target):
    # Valid convolutions discard the entire crop halo. No synthetic crop
    # boundaries enter the loss. Flat luma has identically zero residual.
    skip = mx.conv2d(x, centered(params["w0"]))
    h = skip
    for i in range(1, 4):
        b = params[f"b{i}"]
        a = mx.conv2d(h, params[f"w{i}"]) + b
        h = mx.maximum(a, 0.125 * a) - mx.maximum(b, 0.125 * b)
    residual = mx.conv2d(h + skip[:, 3:-3, 3:-3], params["w4"])
    e = residual - target
    return mx.mean(e * e + 0.04 * mx.abs(e))


def train(rng, params, images, teachers, steps):
    # Random source offsets include both parities independently on each axis.
    side = (CROP + 2 * DEPTH) * 2
    windows = np.lib.stride_tricks.sliding_window_view
    inputs = windows(images, (side, side), axis=(1, 2))
    labels = windows(teachers, (4 * CROP, 4 * CROP), axis=(1, 2))
    optimizer = optim.Adam(optim.cosine_decay(0.002, steps, end=0.00005),
                           bias_correction=True)
    optimizer.init(params)
    grad = mx.value_and_grad(objective)

    @partial(mx.compile, inputs=optimizer.state, outputs=optimizer.state)
    def update(p, x, y):
        loss, gradients = grad(p, x, y)
        return optimizer.apply_gradients(gradients, p), loss

    for step in range(steps):
        frames, rows, cols = [rng.integers(size, size=16) for size in inputs.shape[:3]]
        patches = inputs[frames, rows, cols]
        targets = labels[frames, 2 * rows + 4 * DEPTH, 2 * cols + 4 * DEPTH]
        center = patches[:, 2 * DEPTH:-2 * DEPTH, 2 * DEPTH:-2 * DEPTH]
        delta = targets - center.repeat(2, axis=1).repeat(2, axis=2)
        params, loss = update(params, mx.array(pack(patches, 2)), mx.array(pack(delta, 4)))
        mx.eval(params, optimizer.state, loss)
        if step == 0 or (step + 1) % 500 == 0 or step + 1 == steps:
            print(f"step={step+1} patch_loss={loss.item():.8f}", flush=True)
    return params


def reference(params, image):
    # Independent NumPy crosses all image boundaries by replicating whole
    # packed sites at each layer, and unpacks phases in row-major order.
    x = pack(image[None], 2)[0]
    for i in range(DEPTH):
        padded = np.pad(x, ((1, 1), (1, 1), (0, 0)), mode="edge")
        taps = np.lib.stride_tricks.sliding_window_view(padded, (3, 3), axis=(0, 1))
        if i == 0:
            taps = taps - x[:, :, :1, None, None]
        x = np.einsum("ijcyx,oyxc->ijo", taps, params[f"w{i}"], optimize=True)
        if i == 0:
            skip = x
        elif i < 4:
            b = params[f"b{i}"]
            x = np.maximum(x + b, (x + b) / 8) - np.maximum(b, b / 8)
            if i == 3:
                x = x + skip
    h, w = image.shape
    delta = x.reshape(h // 2, w // 2, 4, 4).transpose(0, 2, 1, 3).reshape(2*h, 2*w)
    return delta + image.repeat(2, axis=0).repeat(2, axis=1)


def export(params):
    params = dict(params, w0=centered(params["w0"]))
    p = {k: np.array(v).astype("<f2").astype(np.float32) for k, v in params.items()}
    # Each 4x4 matrix has four input columns and four output rows in Metal.
    blocks = []
    for i in range(DEPTH):
        weight = p[f"w{i}"].reshape(4, 4, 3, 3, -1, 4)
        blocks.append(weight.transpose(2, 3, 4, 0, 5, 1).ravel())
    blocks.extend(p[f"b{i}"] for i in (1, 2, 3))
    blob = np.concatenate(blocks).astype("<f2")
    if blob.size != 9840 or not np.isfinite(blob).all():
        raise ValueError("Invalid packed parameters")
    OUT.mkdir(exist_ok=True, parents=True)
    blob.tofile(OUT / "weights.f16")
    print(f"seed={SEED} weights_sha256={hashlib.sha256(blob.tobytes()).hexdigest()}")
    image = np.random.default_rng(37).uniform(.05, .95, (26, 34)).astype("<f2")
    image[0, 0], image[-1, -1] = 1, 0
    image.tofile(OUT / "check.y")
    reference(p, image.astype(np.float32)).astype("<f2").tofile(OUT / "check.x2")
    return p


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--steps", type=int, default=3000, help="0 exports untrained weights")
    args = parser.parse_args()
    if args.steps < 0:
        parser.error("steps must be nonnegative")
    rng = np.random.default_rng(SEED)
    params = initialize(rng)
    if args.steps:
        images = np.stack([load(i, "y", 1) for i in range(20)])
        teachers = np.stack([load(i, "x2", 2) for i in range(20)])
        params = train(rng, params, images, teachers, args.steps)
    p = export(params)
    if args.steps:
        for i in range(20, 24):
            err = reference(p, load(i, "y", 1)) - load(i, "x2", 2)
            print(f"NumPy vs teacher {i:03d} rmse={np.sqrt(np.mean(err**2)):.6f} "
                  f"max={np.abs(err).max():.6f}")


if __name__ == "__main__":
    main()
