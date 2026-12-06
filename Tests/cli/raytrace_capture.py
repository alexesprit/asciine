"""Exercise deterministic standalone captures using real Metal execution."""
import math
import os
import struct
import subprocess
import tempfile
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "Tools" / "testing"))

from temporal_capture import Capture, Outcome


def capture(root, name, *options, freeze=True):
    diagnostics = root / name
    subprocess.run(
        ["build/asciine-render", "raytrace", "--size", "960x600", *(["--freeze"] if freeze else []),
         "--out", str(root / (name + ".png")), "--diagnostics", str(diagnostics), *options],
        check=True, stdout=subprocess.DEVNULL,
    )
    return diagnostics


def words(folder, name):
    return list(struct.iter_unpack("<I", (folder / name).read_bytes()))


def check_street_lamp(root):
    common = ("--scene", "ocean-drive", "--mode", "rt4", "--street-lamp-close",
              "--ocean-time", "00:00", "--time", "8.6", "--wetness", "0",
              "--denoise", "off", "--samples", "64", "--accumulate", "256")
    off = capture(root, "lamp-off", *common)
    explicit_off = capture(root, "lamp-explicit-off", *common, "--street-lamp", "off")
    for name in ("tags.u32", "raw-attributes.f32", "cells.rgba8"):
        assert (off / name).read_bytes() == (explicit_off / name).read_bytes(), name
    zero = capture(root, "lamp-zero", *common, "--street-lamp", "area", "--street-lamp-intensity", "0")
    lit = capture(root, "lamp-lit", *common, "--street-lamp", "area")
    tags = words(zero, "tags.u32")
    assert tags == words(lit, "tags.u32"), "Lamp intensity changed primary intersections"
    assert not any(tag >> 8 == 60 for tag, in words(off, "tags.u32"))
    dark_pixels, lit_pixels = [
        list(struct.iter_unpack("<4f", (folder / "raw-attributes.f32").read_bytes()))
        for folder in (zero, lit)
    ]
    for surface, threshold in ((0x102, 0.02), (0x3c0b, 10)):
        assert any(
            tag == surface and after[0] * after[3] - before[0] * before[3] > threshold
            for (tag,), before, after in zip(tags, dark_pixels, lit_pixels)
        ), f"Missing lamp radiance on surface {surface:#x}"
    invalid = subprocess.run(
        ["build/asciine-render", "raytrace", "--scene", "ocean-drive", "--mode", "raster",
         "--street-lamp", "area"], capture_output=True, text=True,
    )
    assert invalid.returncode and "full Ocean Drive scene in RT4" in invalid.stderr


def check_production_lighting(root):
    common = ("--scene", "ocean-drive", "--mode", "rt4", "--production-lighting",
              "--ocean-time", "00:00", "--seed", "7", "--samples", "4")
    fixed = (*common, "--time", "7.25")
    baseline = capture(root, "production-lighting", *fixed)
    another_sample_seed = capture(root, "production-lighting-seed", *fixed, "--sample-seed", "17")
    tags = words(baseline, "tags.u32")
    park_lamps = set(range(72, 81, 2))
    hotel_lamps = set(range(73, 81, 2))
    owners = {tag >> 8 for tag, in tags}
    assert park_lamps & owners and hotel_lamps & owners, "Both curb rows must be visible"
    assert tags == words(another_sample_seed, "tags.u32"), "The sample seed must preserve the scene"
    assert (baseline / "raw-attributes.f32").read_bytes() != (another_sample_seed / "raw-attributes.f32").read_bytes()

    series = capture(root, "production-lighting-rain", *common, "--time", "1.17", "--rain-mode", "on",
                     "--temporal", "bounded", "--sequence", "2")
    rain = Path(f"{series}-0001")
    tags = words(rain, "tags.u32")
    glyphs = (rain / "cells.rgba8").read_bytes()[3::4]
    assert (0, Outcome.ACCEPTED) in Capture(rain).events(), "Street-lit rain fixture did not reuse history"
    owners = {tag >> 8 for tag, in tags}
    assert park_lamps & owners and hotel_lamps & owners, "Both curb rows must remain visible in rain"
    assert any(owner >= 96 for owner in owners), "The rain fixture must include traffic"
    assert any(tag & 255 == 2 and glyph == ord("'") - 32 for (tag,), glyph in zip(tags, glyphs)), (
        "Headlight splashes must remain visible with production area sampling"
    )


def check_progressive_sequence(root):
    common = ("--mode", "rt4", "--samples", "4", "--sequence", "3", "--denoise", "off")
    capture(root, "static", *common)
    capture(root, "static-history", *common, "--progressive")
    capture(root, "camera", *common, "--motion-stress", "camera", freeze=False)
    capture(root, "camera-history", *common, "--motion-stress", "camera", "--progressive", freeze=False)

    def raw(name, index):
        return (root / f"{name}-{index:04}" / "raw-attributes.f32").read_bytes()

    assert raw("static", 0) == raw("static-history", 0)
    assert raw("static", 1) != raw("static-history", 1), "A fixed scene should retain its history"
    for index in range(3):
        assert raw("camera", index) == raw("camera-history", index), "Camera motion must invalidate radiance history"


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

        reference_options = ("--mode", "rt4", "--denoise", "off", "--trace-seed", "271828")
        single = capture(root, "reference-single", *reference_options, "--samples", "16")
        sequence = capture(root, "reference-sequence", *reference_options, "--samples", "4",
                           "--reference-spp", "16", "--sequence", "2")
        first, second = (Path(f"{sequence}-{i:04}") for i in range(2))
        raw = "raw-attributes.f32"
        assert (first / "tags.u32").read_bytes() == (s1 / "tags.u32").read_bytes()
        batched = (first / raw).read_bytes()
        unbatched = (single / raw).read_bytes()
        assert batched == (second / raw).read_bytes(), "Reference history carried into next frame"
        assert len(batched) == len(unbatched)
        assert all(math.isclose(a, b, rel_tol=1e-6, abs_tol=1e-7)
                   for (a,), (b,) in zip(struct.iter_unpack("<f", batched), struct.iter_unpack("<f", unbatched)))

        temporal = capture(root, "temporal", *reference_options, "--samples", "4",
                           "--temporal", "bounded", "--sequence", "4")
        temporal_first = Path(f"{temporal}-0000")
        temporal_last = Path(f"{temporal}-0003")
        assert all(math.isclose(a, b, rel_tol=1e-6, abs_tol=1e-7)
                   for (a,), (b,) in zip(struct.iter_unpack("<f", (temporal_last / raw).read_bytes()),
                                         struct.iter_unpack("<f", unbatched)))
        assert (temporal_first / "fresh-radiance.f32").read_bytes() != (temporal_last / "fresh-radiance.f32").read_bytes()
        stats = Capture(temporal_last).temporal_layers().stats
        active = [stat for stat in stats if stat.effective_paths > 0]
        assert active and all(stat.age == 4 and math.isclose(stat.effective_paths, 16, rel_tol=1e-6)
                              and stat.prior_weight == 0.75 for stat in active)

        for spp in (1, 2, 4):
            fixed_options = (*reference_options, "--samples", str(spp), "--sequence", "4")
            fixed = capture(root, f"fixed-{spp}", *fixed_options)
            combined = capture(root, f"combined-{spp}", *fixed_options, "--temporal", "bounded")
            control = capture(root, f"fresh-{spp}", *fixed_options, "--temporal", "bounded", "--fresh-only")
            for frame in range(4):
                fixed_frame, mixed_frame, control_frame = (Path(f"{x}-{frame:04}") for x in (fixed, combined, control))
                assert (mixed_frame / "fresh-radiance.f32").read_bytes() == (control_frame / "fresh-radiance.f32").read_bytes()
                assert (control_frame / "temporal-radiance.f32").read_bytes() == (control_frame / "fresh-radiance.f32").read_bytes()
                assert (fixed_frame / raw).read_bytes() == (control_frame / raw).read_bytes()

        for incompatible in (("--samples", "8"), ("--accumulate", "8"),
                             ("--reference-spp", "16", "--trace-seed", "7")):
            process = subprocess.run(
                ["build/asciine-render", "raytrace", "--mode", "rt4", "--denoise", "off",
                 "--temporal", "bounded", *incompatible], capture_output=True,
            )
            assert process.returncode != 0 and b"Bounded temporal accumulation requires" in process.stderr

        cut_args = ("--mode", "rt4", "--samples", "2", "--motion-stress", "cut", "--sequence", "13")
        cut_control = capture(root, "cut-off", *cut_args, freeze=False)
        cut_fresh = capture(root, "cut-fresh", *cut_args, "--temporal", "bounded", "--fresh-only", freeze=False)
        cut_frame, control_frame = (Path(f"{series}-0012") for series in (cut_fresh, cut_control))
        assert (cut_frame / raw).read_bytes() == (control_frame / raw).read_bytes(), "A cut rewound fresh samples"
        cut = Capture(cut_frame)
        assert set(cut.events()) == {(11, None), (2, Outcome.REJECTED)}
        assert cut.meta["frame"] == 12 and cut.meta["samples"] == 2 and cut.meta["freshOnly"]
        montage = root / "montage"
        subprocess.run(["python3", "Tools/testing/temporal_montage.py", str(cut_frame), str(montage)], check=True)
        assert (montage / "index.html").is_file() and len(list(montage.glob("*.png"))) == 9

        deform = capture(root, "deform", "--scene", "ocean-drive", "--require-assets", "--mode", "rt4",
                         "--samples", "2", "--sequence", "2", "--temporal", "bounded",
                         "--rain-mode", "on", "--visible-rain", freeze=False)
        deform_frame = Path(f"{deform}-0001")
        deform_capture = Capture(deform_frame)
        palm_events = [event for event, (tag,) in zip(
            deform_capture.events(), deform_capture.plane("tags.u32"), strict=True
        ) if tag & 255 == 9]
        assert (0, Outcome.ACCEPTED) in palm_events, "No animated palm cell reused the previous pose"

        common = ("--scene", "ocean-drive", "--require-assets", "--ocean-time", "12:00", "--time", "7.25")
        raster = capture(root, "raster", *common, "--mode", "raster")
        traced = capture(root, "traced", *common, "--mode", "rt1")
        palms = capture(root, "cpu-palms", *common, "--mode", "rt1", "--cpu-palms")
        r, t, p = [words(path, "tags.u32") for path in (raster, traced, palms)]
        assert len(r) == len(t) == len(p) == 192 * 60
        assert sum(a != b for a, b in zip(r, t)) <= 10, "Raster/RT edge regression"
        assert sum(a != b for a, b in zip(p, t)) <= 2, "Palm pose coverage regression"

        step = capture(root, "lighting-step", "--scene", "ocean-drive", "--mode", "rt4", "--samples", "4",
                       "--ocean-time", "00:00", "--day-at", "2", "--temporal", "bounded", "--sequence", "3")
        before_step = Capture(Path(f"{step}-0001")).events()
        after_step = Capture(Path(f"{step}-0002")).events()
        assert (0, Outcome.ACCEPTED) in before_step, "Static receivers never reused history"
        assert all(event in ((11, None), (1, Outcome.REJECTED)) for event in after_step), \
            "Old lighting survived an explicit clock change"

        common = ("--scene", "ocean-drive", "--require-assets", "--mode", "rt4", "--rain-mode", "on",
                  "--time", "1.17", "--samples", "4")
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
        check_street_lamp(root)
        check_production_lighting(root)
        check_progressive_sequence(root)
    # Palms refit alongside the street and nine static curb lamps, with traffic disabled.
    soak = subprocess.check_output(
        ["build/asciine-render", "raytrace", "--scene", "ocean-drive", "--require-assets", "--mode", "rt2",
         "--size", "320x200", "--time", "28", "--rain-mode", "on", "--soak", "16"],
        env={**os.environ, "ASCIINE_OCEAN_NO_TRAFFIC": "1"}, text=True,
    )
    assert "frame=16 instances=11 refits=16 rebuilds=0 mesh_refits=16" in soak, soak
    print("Deterministic Spheres and Ocean Drive CLI captures passed.")


if __name__ == "__main__":
    main()
