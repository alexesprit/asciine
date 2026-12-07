"""Deterministic temporal tooling tests. No renderer or Metal is required."""

import json
import math
from pathlib import Path
import struct
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "Tools" / "testing"))

from temporal_capture import BASE_PLANES, TEMPORAL_PLANES, Capture, Frame, Outcome, count_events, decode_event
from temporal_compare import artifact_digest, check_stages, checked_capture, timing_summary, verify_artifacts
from temporal_metrics import Measurement, measure


class TemporalToolsTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.folder = self.root / "grid-0000"
        self.folder.mkdir()
        self.planes = BASE_PLANES | TEMPORAL_PLANES
        self.meta = dict(version=1, cols=3, rows=1, width=30, height=10, frame=0, samples=2,
                         temporal="bounded", freshOnly=False, scene="spheres", sceneSeed=7, traceSeed=7,
                         device="Fixture", arguments=["render", "raytrace"], planes=list(self.planes),
                         composite="scene.png", camera=[0.0] * 17)
        self.write_manifest()
        for name, code in self.planes.items():
            (self.folder / name).write_bytes(bytes(3 * struct.calcsize("<" + code)))
        self.write_plane("tags.u32", (0x102,), (0x302,), (0,))
        self.write_plane("cells.rgba8", (0, 0, 0, 17), (0, 0, 0, 22), (0, 0, 0, 0))
        self.write_plane("raw-attributes.f32", (2, 2, 2, 0.5), (2, 2, 2, 1), (0, 0, 0, 0))
        for name in ("fresh-radiance.f32", "temporal-radiance.f32"):
            self.write_plane(name, (1, 1, 1, 1), (2, 2, 2, 1), (0, 0, 0, 0))
        self.write_plane("temporal-stats.f32", (3, 4, 0.2, 0.75), (1, 2, 0.1, 0), (0, 0, 0, 0))
        self.write_plane("temporal-events.u32", (8 | 1 << 8,), (11 | 2 << 8,), (11,))
        (self.root / "command.json").write_text(json.dumps(self.meta["arguments"]))

    def write_manifest(self, **updates):
        (self.folder / "capture.json").write_text(json.dumps({**self.meta, **updates}))

    def write_plane(self, name, *pixels):
        (self.folder / name).write_bytes(b"".join(struct.pack("<" + self.planes[name], *pixel) for pixel in pixels))

    def test_capture_and_history(self):
        capture = Capture(self.folder)
        frame = capture.frame()
        self.assertEqual(frame.tags, [0x102, 0x302, 0])
        self.assertEqual(frame.glyphs, [17, 22, 0])
        for actual, expected in zip(frame.luminance, [1, 2, 0], strict=True):
            self.assertAlmostEqual(actual, expected)
        layers = capture.temporal_layers()
        self.assertEqual(layers.stats[0].prior_weight, 0.75)
        counts = count_events([decode_event(0), *layers.events])
        self.assertEqual(counts, {(0, Outcome.ACCEPTED): 1, (8, Outcome.PARTIAL): 1, (11, Outcome.REJECTED): 1})
        self.assertIsNone(layers.events[-1].outcome)
        self.write_plane("temporal-events.u32", (8 | 1 << 8,), (11,), (11,))
        with self.assertRaisesRegex(ValueError, "Invalid temporal diagnostics"):
            Capture(self.folder).temporal_layers()
        with self.assertRaisesRegex(ValueError, "Unrecognized temporal event"):
            decode_event(11 | 1 << 8)

    def test_invalid_manifest_and_plane(self):
        self.write_manifest(version=2)
        with self.assertRaisesRegex(ValueError, "version"):
            Capture(self.folder)
        self.write_manifest(planes=list(BASE_PLANES))
        with self.assertRaisesRegex(ValueError, "plane list"):
            Capture(self.folder)
        self.write_manifest()
        (self.folder / "cells.rgba8").write_bytes(bytes(13))
        with self.assertRaisesRegex(ValueError, "Incorrect size"):
            Capture(self.folder)

    def test_incompatible_capture(self):
        config = dict(fixture="camera", seed=7, trace_seed=7, samples=2, mode="bounded", device="Fixture")
        checked_capture(self.root, 0, **config)
        with self.assertRaisesRegex(ValueError, "Incompatible configuration"):
            checked_capture(self.root, 0, **{**config, "samples": 4})
        self.write_manifest(camera=[1.0] * 17)
        with self.assertRaisesRegex(ValueError, "Incompatible configuration"):
            checked_capture(self.root, 0, **config, signature=())

    def test_metrics(self):
        previous = Frame([1, 0, 0], [1, 0, 0], [1, 0, 0])
        prior_ref = Frame([1, 0, 0], [1, 0, 0], [1, 0, 0])
        reference = Frame([1, 2, 0], [1, 3, 0], [3, 1, 0])
        current = Frame([1, 2, 0], [2, 3, 0], [2, 3, 100])
        result = measure(current, reference, previous, prior_ref, lambda i, tag: i == 1 and tag == 2)
        self.assertEqual(result, Measurement(covered=2, squared_error=5, signed_error=1, stable_tags=1,
                                            stable_glyphs=1, extra_glyph_flips=1, residual_step_squared=1,
                                            changed_lighting=1, signed_lag=1, tag_changes=1, tag_change_squared=4,
                                            region_cells=1, region_squared=4))
        combined = Measurement()
        combined.add(result)
        self.assertEqual(combined, result)
        with self.assertRaisesRegex(ValueError, "coverage differ"):
            measure(current, prior_ref)

    def test_stage_provenance_and_artifacts(self):
        captured = dict(renderer={"render": "a"}, host=["test"], common=["--mode", "rt4"],
                        seeds=[7, 23], fixtures={"camera": "camera", "cut": "cut"}, device="Fixture")
        benchmarked = {**captured, "seeds": [7], "fixtures": {"camera": "camera"}}
        check_stages(captured, benchmarked)
        for key, value in (("renderer", {"render": "b"}), ("common", ["--mode", "rt1"]),
                           ("device", "Other"), ("seeds", [8]), ("fixtures", {"camera": "combined"})):
            with self.subTest(key=key), self.assertRaises(ValueError):
                check_stages(captured, {**benchmarked, key: value})
        self.folder.rename(self.root / "captures")
        record = {"artifacts": artifact_digest(self.root / "captures")}
        verify_artifacts(self.root, "capture", record)
        (self.root / "captures" / "tags.u32").write_bytes(bytes(12))
        with self.assertRaisesRegex(ValueError, "artifacts differ"):
            verify_artifacts(self.root, "capture", record)

    def test_timing_trials(self):
        log = self.root / "run.log"
        lines = [f"profile={profile} trial={trial} n=4 gpu={trial} fps=20 alloc=80"
                 for profile in ("false", "true") for trial in range(1, 4)]
        log.write_text("\n".join(lines))
        self.assertEqual(timing_summary(log, 4, "off")["gpu_ms"], 2)
        self.assertTrue(math.isnan(timing_summary(log, 4, "bounded")["temporal_ms"]))
        with self.assertRaisesRegex(ValueError, "Unexpected benchmark trial"):
            timing_summary(log, 6, "off")
        log.write_text("\n".join([*lines, lines[0]]))
        with self.assertRaisesRegex(ValueError, "Unexpected benchmark trial"):
            timing_summary(log, 4, "off")


if __name__ == "__main__":
    unittest.main()
