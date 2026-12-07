"""Exercise deterministic standalone captures using real Metal execution."""
import math
import os
import struct
import subprocess
import tempfile
from pathlib import Path


def capture(root, name, *options):
    diagnostics = root / name
    subprocess.run(
        ["build/asciine-render", "raytrace", "--size", "960x600", "--freeze",
         "--out", str(root / (name + ".png")), "--diagnostics", str(diagnostics), *options],
        check=True, stdout=subprocess.DEVNULL,
    )
    return diagnostics


def words(folder, name):
    return list(struct.iter_unpack("<I", (folder / name).read_bytes()))


def main():
    with tempfile.TemporaryDirectory() as temporary:
        root = Path(temporary)
        s1 = capture(root, "spheres-1", "--mode", "rt4", "--samples", "4")
        s2 = capture(root, "spheres-2", "--mode", "rt4", "--samples", "4")
        s3 = capture(root, "spheres-3", "--mode", "rt4", "--samples", "4", "--seed", "8")
        for file in ("tags.u32", "raw-attributes.f32", "cells.rgba8"):
            assert (s1 / file).read_bytes() == (s2 / file).read_bytes(), file
        assert (s1 / "raw-attributes.f32").read_bytes() != (s3 / "raw-attributes.f32").read_bytes()
        assert (s1 / "attributes.f32").read_bytes() != (s1 / "raw-attributes.f32").read_bytes()
        assert (s1 / "tags.u32").read_bytes() == (s3 / "tags.u32").read_bytes()

        common = ("--scene", "ocean-drive", "--require-assets", "--ocean-time", "12:00", "--time", "7.25")
        raster = capture(root, "raster", *common, "--mode", "raster")
        traced = capture(root, "traced", *common, "--mode", "rt1")
        palms = capture(root, "cpu-palms", *common, "--mode", "rt1", "--cpu-palms")
        r, t, p = [words(path, "tags.u32") for path in (raster, traced, palms)]
        assert len(r) == len(t) == len(p) == 192 * 60
        assert sum(a != b for a, b in zip(r, t)) <= 10, "Raster/RT edge regression"
        assert sum(a != b for a, b in zip(p, t)) <= 2, "Palm pose coverage regression"

        common = ("--scene", "ocean-drive", "--require-assets", "--mode", "rt4", "--rain-mode", "on",
                  "--time", "0.17", "--samples", "4")
        dry_overlay = capture(root, "hidden-rain", *common)
        wet_overlay = capture(root, "visible-rain", *common, "--visible-rain")
        styled_overlay = capture(root, "styled-rain", *common, "--visible-rain", "--glyph-style", "blocks")
        for file in ("tags.u32", "effects.f32", "attributes.f32", "raw-attributes.f32"):
            assert (dry_overlay / file).read_bytes() == (wet_overlay / file).read_bytes(), file
            assert (styled_overlay / file).read_bytes() == (wet_overlay / file).read_bytes(), file
        a, b = [(folder / "cells.rgba8").read_bytes() for folder in (dry_overlay, wet_overlay)]
        tags = words(wet_overlay, "tags.u32")
        changed = [i for i in range(len(tags)) if a[i*4:i*4+4] != b[i*4:i*4+4]]
        assert all(tags[i][0] & 255 not in (5, 6) for i in changed), "Rain crossed an emissive surface"
        rain_glyphs = {ord(glyph) - 32 for glyph in "|/\\"}
        assert any(tags[i][0] & 255 not in (0, 2) and b[i*4+3] in rain_glyphs for i in changed), "Foreground rain"
        splashes = [i for i in changed if b[i*4+3] == ord("'") - 32]
        assert splashes and all(tags[i][0] & 255 == 2 for i in splashes), "Headlight splashes on pavement"
        expected = bytearray(b)
        for i in changed:
            expected[i * 4 + 3] |= 128
        assert (styled_overlay / "cells.rgba8").read_bytes() == expected, "Explicit rain atlas flags"
        assert all(math.isfinite(value) and value >= 0
                   for rgba in struct.iter_unpack("<4f", (wet_overlay / "raw-attributes.f32").read_bytes())
                   for value in rgba), "Finite nonnegative raw radiance"
    # This configuration changes BLAS geometry even though no vehicle transforms change.
    soak = subprocess.check_output(
        ["build/asciine-render", "raytrace", "--scene", "ocean-drive", "--require-assets", "--mode", "rt2",
         "--size", "320x200", "--time", "28", "--rain-mode", "on", "--soak", "16"],
        env={**os.environ, "ASCIINE_OCEAN_NO_TRAFFIC": "1"}, text=True,
    )
    assert "frame=16 instances=2 refits=16 rebuilds=0 mesh_refits=16" in soak, soak
    print("Deterministic Spheres and Ocean Drive CLI captures passed.")


if __name__ == "__main__":
    main()
