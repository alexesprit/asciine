#!/usr/bin/env python3
"""Capture the glyph experiment from the packaged offscreen renderer."""

import argparse
import subprocess
from pathlib import Path


STYLES = ("classic", "blocks", "eighths", "dots", "lines")
SCENES = (
    ("aquarium", None),
    ("spheres", None),
    ("ocean-drive", "13:00"),
    ("ocean-drive", "00:00"),
)
MODES = ("cpu", "raster", "rt4")
DENSITIES = ("1", "0.5")
SIZE = "960x600"
FONT = "/System/Library/Fonts/Menlo.ttc"


def run(*args, **kwargs):
    return subprocess.run(args, check=True, **kwargs)


def sheet(images, labels, output, geometry, crop=None):
    args = ["magick", "montage", "-font", FONT, "-pointsize", "20"]
    for image, label in zip(images, labels):
        args += ["(", "-label", label, str(image)]
        if crop:
            args += ["-crop", crop, "+repage", "-scale", "300%"]
        args += [")"]
    args += ["-tile", "3x", "-geometry", geometry, "-background", "#e8e8e8", str(output)]
    run(*args)


def capture(tool, output):
    for scene, clock in SCENES:
        for mode in MODES:
            if scene == "aquarium" and mode == "rt4":
                continue
            for density in DENSITIES:
                label = "-".join(filter(None, (scene, clock and clock.replace(":", ""), mode, density)))
                folder = output / label
                folder.mkdir()
                shared = [tool, "--scene", scene, "--size", SIZE, "--scale", "1", "--seed", "7",
                          "--no-hud", "--cell-scale", density, "--backend", "cpu" if mode == "cpu" else "gpu"]
                if mode == "rt4":
                    shared += ["--technique", "path-tracing"]
                if clock:
                    shared += ["--ocean-time", clock]
                images = []
                with (folder / "capture.log").open("w") as log:
                    for style in STYLES:
                        flags = shared + ["--glyph-style", style]
                        image = folder / f"{style}.png"
                        images.append(image)
                        run(*flags, "--times", "7.25", "--out", str(image), stderr=log)
                        with subprocess.Popen(flags + ["--video", "7.25,1,24"], stdout=subprocess.PIPE,
                                              stderr=log) as renderer:
                            run("ffmpeg", "-nostdin", "-v", "error", "-f", "rawvideo",
                                "-pix_fmt", "bgra", "-video_size", SIZE, "-framerate", "24", "-i", "-",
                                "-an", "-vf", "format=yuv420p", "-c:v", "libx264", "-crf", "15",
                                str(folder / f"{style}.mp4"), stdin=renderer.stdout, stderr=log)
                            if renderer.wait():
                                raise RuntimeError(f"Video capture failed for {label} / {style}")
                sheet(images, STYLES, folder / "comparison.png", "480x300+4+4")
                if scene == "spheres":
                    sheet(images, STYLES, folder / "cell-crop.png", "+4+4", "92x56+420+112")


def benchmark(tool, baseline, output):
    for density in DENSITIES:
        for mode in MODES:
            common = ["raytrace", "--scene", "spheres", "--mode", mode, "--size", SIZE,
                      "--cell-scale", density, "--freeze", "--benchmark"]
            with (output / f"{density}-{mode}-before.log").open("w") as log:
                run(baseline, *common, stdout=log, stderr=subprocess.STDOUT)
            for style in STYLES:
                with (output / f"{density}-{mode}-{style}.log").open("w") as log:
                    run(tool, *common, "--glyph-style", style, stdout=log, stderr=subprocess.STDOUT)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    parser.add_argument("--tool", default="build/asciine-render")
    parser.add_argument("--baseline", help="Run benchmarks using the preserved pre-change executable")
    args = parser.parse_args()
    args.output.mkdir(parents=True)
    if args.baseline:
        benchmark(args.tool, args.baseline, args.output)
    else:
        capture(args.tool, args.output)


if __name__ == "__main__":
    main()
