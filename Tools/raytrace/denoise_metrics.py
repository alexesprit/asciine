"""Summarize frozen and moving 960x600 (192x60 cell) capture experiments."""
import argparse
import math
import statistics
import struct
from pathlib import Path


def frame(folder):
    def data(name, fmt):
        return list(struct.iter_unpack(fmt, (folder / name).read_bytes()))

    tags = [tag for tag, in data("tags.u32", "<I")]
    blockers = [int(effect[0]) for effect in data("effects.f32", "<4f")]
    radiance = [tuple(rgb * alpha for rgb in (r, g, b))
                for r, g, b, alpha in data("attributes.f32", "<4f")]
    glyphs = (folder / "cells.rgba8").read_bytes()[3::4]
    assert len(tags) == len(glyphs) == len(radiance) == 11520
    assert all(math.isfinite(value) and value >= 0 for pixel in radiance for value in pixel)
    return tags, blockers, radiance, glyphs


def error(a, b):
    return sum(abs(x - y) for x, y in zip(a, b)) / 3


def mean(values):
    return statistics.mean(values) if values else float("nan")


def neighbors(i):
    if i % 192 < 191:
        yield i + 1
    if i < 192 * 59:
        yield i + 192


def measure(sequence, references):
    errors, glyphs, edge, shadow, road = [], [], [], [], []
    changes, color, held, follows = [], [], [], []
    for index, (t, b, r, g) in enumerate(sequence):
        tt, bb, rr, gg = references[index]
        assert t == tt, "The tested and reference geometry revisions differ"
        for i, tag in enumerate(t):
            if not tag:
                continue
            difference = error(r[i], rr[i])
            errors.append(difference)
            glyphs.append(g[i] != gg[i])
            if any(t[j] != tag for j in neighbors(i)):
                edge.append(difference)
            if any(t[j] == tag and bb[j] != bb[i] for j in neighbors(i)):
                shadow.append(difference)
            if tag == 0x102:
                road.append(difference)
            if index and sequence[index - 1][0][i] == tag:
                prior = sequence[index - 1]
                ref_prior = references[index - 1]
                changes.append(g[i] != prior[3][i])
                color.append(error(r[i], prior[2][i]))
                if tag == 0x102 and ref_prior[0][i] == tag and error(rr[i], ref_prior[2][i]) > 0.06:
                    if gg[i] != ref_prior[3][i]:
                        held.append(g[i] == prior[3][i])
                    follows.append((max(r[i]) - max(prior[2][i])) *
                                   (max(rr[i]) - max(ref_prior[2][i])) > 0)
    values = [errors, glyphs, edge, shadow, road, changes, color, held, follows]
    return " ".join(f"{mean(v):.4f}" for v in values) + f" n_road_response={len(follows)}"


def read(root, pattern):
    return [frame(folder) for folder in sorted(root.glob(pattern))]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    parser.add_argument("--extra", type=Path, help="Candidate capture directory")
    args = parser.parse_args()
    root = args.directory
    frozen = frame(root / "ref-grid")
    moving = read(root, "moving-64-off-grid-*")
    print("configuration  rgb_mae glyph_error edge_mae shadow_mae road_mae glyph_change color_change held follows")
    for directory in filter(None, (root, args.extra)):
        for samples in (1, 2, 4, 8, 16, 64):
            for kind, ref in (("static", [frozen] * 8), ("moving", moving)):
                for denoise in ("off", "spatial", "stable", "adaptive"):
                    label = f"{kind}-{samples}-{denoise}"
                    sequence = read(directory, f"{label}-grid-*")
                    if sequence:
                        print(directory.name, label, measure(sequence, ref))


if __name__ == "__main__":
    main()
