import copy
import json
from pathlib import Path
import subprocess
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

from artifacts import SCHEMA, build_artifact, identity, runtime_manifest, validate, write_json
from benchmark import (
    blocks,
    describe,
    frame_count,
    measured_plan,
    parse_result,
    percent,
    require_compatible,
    scan_summary,
)

PROTOCOL = {"schemaVersion": 2, "measurementVersion": 1}
PLAN = {
    "firstWarmupFrame": 0,
    "warmupFrames": 30,
    "firstMeasuredFrame": 30,
    "measuredFrames": 2,
    "prewarmMS": 250,
    "profile": False,
}
TIMINGS = {
    "loopMSPerFrame": 2,
    "processCPUMSPerFrame": 0.9,
    "threadCPUMSPerFrame": 0.8,
    "gpuMSPerFrame": 0.4,
    "preparationMSPerFrame": 0.7,
    "medianLatencyMS": 1.5,
    "p95LatencyMS": 1.6,
    "maxLatencyMS": 1.6,
    "completionsPerSecond": 500,
}


def trial():
    return PROTOCOL | {
        "status": "completed",
        "completedFrames": 2,
        "plan": PLAN.copy(),
        "arguments": ["--benchmark-trial"],
        "workload": {
            "scene": "aquarium",
            "viewport": [1080, 680],
            "grid": [360, 114],
            "cellPixels": [3, 6],
            "cellScale": 0.5,
            "glyphStyle": "classic",
            "seed": 7,
            "initialSeconds": 7.25,
            "clock": "12:00",
            "simulationStepSeconds": 0,
            "camera": {"motion": "authored"},
            "trace": None,
            "oceanDrive": None,
            "aquarium": {"diagnostics": {"directional": 4}, "trace": None},
            "outputFormat": "bgra8Unorm-sdr",
            "effectiveBackend": "cpu",
            "requestedBackend": "cpu",
            "effectiveTechnique": "rasterization",
            "requestedTechnique": "rasterization",
        },
        "timings": TIMINGS.copy(),
        "durationsMS": {
            "measurement": 4,
            "entryToTarget": 10,
            "warmup": 30,
            "initialization": 12,
            "prewarm": 300,
            "prewarmInitialization": 12,
        },
        "samples": [
            {"latencyMS": 1.4, "preparationMS": 0.6, "gpuMS": 0.5},
            {"latencyMS": 1.6, "preparationMS": 0.8, "gpuMS": 0.3},
        ],
        "environment": {"device": "Apple GPU", "deviceRegistryID": "42", "os": "macOS"},
    }


def trace_workload():
    return {
        "requestedBackend": "gpu",
        "effectiveBackend": "gpu",
        "requestedTechnique": "path-tracing",
        "effectiveTechnique": "path-tracing",
        "trace": {
            "samples": 4,
            "bounces": 2,
            "seed": 7,
            "temporal": "off",
            "freshOnly": False,
            "progressive": False,
            "denoise": "adaptive",
            "areaSampling": "power",
            "multipleImportance": True,
            "fireflyFilter": True,
            "outputTransform": "authored",
        },
    }


def aquarium_trace():
    return {
        "showsTransportBackdrop": True,
        "absorption": None,
        "exposureOverride": 1.5,
        "scatteringOverride": None,
        "keySideOverride": None,
        "fill": 1,
        "pigments": None,
    }


def write_runtime(directory):
    binary = directory / "asciine-render"
    binary.write_text("#!/bin/sh\nprintf '%s\\n' '" + json.dumps(PROTOCOL) + "'\n")
    binary.chmod(0o755)
    for name in ("Shaders/ASCII.metallib", "OceanDrive/test.json"):
        path = directory / name
        path.parent.mkdir()
        path.write_text(name)


class BenchmarkTests(unittest.TestCase):
    def test_profile_order_and_fixed_start(self):
        self.assertEqual(blocks(3), ["ABBA", "BAAB", "ABBA"])
        self.assertEqual(frame_count("aquarium-cpu", "quick"), 30)
        self.assertEqual(frame_count("aquarium-cpu", "standard"), 120)
        self.assertEqual(frame_count("spheres-trace", "quick"), 120)
        self.assertEqual(frame_count("ocean-raster", "standard"), 360)
        settings = SimpleNamespace(workload="spheres-trace", warmup=30, prewarm_ms=250, frames=None, stages=False)
        quick, standard = [measured_plan(settings, choice) for choice in ("quick", "standard")]
        self.assertEqual(quick["firstMeasuredFrame"], standard["firstMeasuredFrame"])
        self.assertEqual(quick["firstMeasuredFrame"], 30)
        self.assertEqual(quick["firstWarmupFrame"], 0)
        self.assertEqual(measured_plan(settings, "standard", 27)["measuredFrames"], 27)

    def parse(self, result):
        return parse_result(json.dumps(result), PROTOCOL, PLAN, ["--benchmark-trial"])

    def test_result_and_optional_fields(self):
        result = trial()
        self.assertEqual(self.parse(result)["timings"]["loopMSPerFrame"], 2)
        self.assertNotIn("stageSamplesMS", result)
        result["extraOptionalMetric"] = 123
        self.assertEqual(self.parse(result)["extraOptionalMetric"], 123)
        for key in ("schemaVersion", "measurementVersion"):
            with self.subTest(key=key):
                version = copy.deepcopy(result)
                version[key] = 99
                with self.assertRaisesRegex(ValueError, "Unsupported"):
                    self.parse(version)

    def test_incomplete_and_bad_samples(self):
        for key, value in (("status", "failed"), ("completedFrames", 1), ("samples", []), ("plan", {})):
            with self.subTest(key=key), self.assertRaisesRegex(ValueError, "Incomplete"):
                self.parse(trial() | {key: value})
        result = trial()
        result["samples"][1]["gpuMS"] = 0
        with self.assertRaisesRegex(ValueError, "Invalid frame"):
            self.parse(result)

    def test_missing_invalid_and_wrong_units(self):
        for value in (None, 0, -2, True, float("inf"), float("nan")):
            with self.subTest(value=value):
                result = trial()
                result["timings"]["gpuMSPerFrame"] = value
                with self.assertRaisesRegex(ValueError, "gpuMSPerFrame"):
                    self.parse(result)
        result = trial()
        del result["timings"]["processCPUMSPerFrame"]
        with self.assertRaisesRegex(ValueError, "processCPU"):
            self.parse(result)
        result = trial()
        result["durationsMS"]["measurement"] = 0.004
        with self.assertRaisesRegex(ValueError, "units"):
            self.parse(result)

    def test_corrupted_aggregates(self):
        for key in (
            "gpuMSPerFrame",
            "preparationMSPerFrame",
            "medianLatencyMS",
            "p95LatencyMS",
            "maxLatencyMS",
            "completionsPerSecond",
            "loopMSPerFrame",
        ):
            with self.subTest(key=key):
                result = trial()
                result["timings"][key] *= 1.02
                with self.assertRaisesRegex(ValueError, f"Inconsistent {key}"):
                    self.parse(result)

    def test_coherent_gpu_and_latency_errors(self):
        result = trial()
        for sample in result["samples"]:
            sample["gpuMS"] *= 1_000
        result["timings"]["gpuMSPerFrame"] *= 1_000
        with self.assertRaisesRegex(ValueError, "GPU command duration exceeds"):
            self.parse(result)

        result = trial()
        for sample in result["samples"]:
            sample["latencyMS"] *= 1_000
        for key in ("medianLatencyMS", "p95LatencyMS", "maxLatencyMS"):
            result["timings"][key] *= 1_000
        with self.assertRaisesRegex(ValueError, "Summed serialized frame latency"):
            self.parse(result)

        # GPU work may overlap the end of preparation after command commit.
        result = trial()
        result["samples"][0]["gpuMS"] = 1.2
        result["timings"]["gpuMSPerFrame"] = 0.75
        self.parse(result)

    def test_cpu_clock_bounds_and_bracketing(self):
        result = trial()
        timings = result["timings"]
        timings["processCPUMSPerFrame"] = 8
        self.parse(result)
        timings["threadCPUMSPerFrame"] = 2.1
        result["durationsMS"]["cpuClockBracketing"] = 0.21
        self.parse(result)
        result["durationsMS"]["cpuClockBracketing"] = 0
        with self.assertRaisesRegex(ValueError, "Calling-thread CPU time exceeds elapsed wall time"):
            self.parse(result)
        timings["threadCPUMSPerFrame"] = 1
        timings["processCPUMSPerFrame"] = 0.5
        with self.assertRaisesRegex(ValueError, "Calling-thread CPU time exceeds process CPU time"):
            self.parse(result)
        result["durationsMS"]["cpuClockBracketing"] = -1
        with self.assertRaisesRegex(ValueError, "Invalid CPU clock bracketing"):
            self.parse(result)

    def test_profile_stage_records(self):
        plan = PLAN | {"profile": True}
        result = trial() | {"plan": plan}
        for stages in (
            None,
            [{}],
            [{}, None],
            [{}, {"trace": -1}],
            [{}, {"trace": True}],
            [{}, {"trace": float("nan")}],
        ):
            with self.subTest(stages=stages), self.assertRaisesRegex(ValueError, "Invalid stage records"):
                parse_result(json.dumps(result | {"stageSamplesMS": stages}), PROTOCOL, plan, result["arguments"])
        overlapping = [{"raster": 0.4, "composite": 0.4}, {}]
        parse_result(json.dumps(result | {"stageSamplesMS": overlapping}), PROTOCOL, plan, result["arguments"])
        with self.assertRaisesRegex(ValueError, "Unexpected stage records"):
            self.parse(trial() | {"stageSamplesMS": overlapping})

    def test_technique_configuration(self):
        result = trial()
        result["workload"].update(trace_workload())
        with self.assertRaisesRegex(ValueError, "Missing aquarium trace"):
            self.parse(result)
        result["workload"]["aquarium"]["trace"] = aquarium_trace()
        self.parse(result)
        for trace in (None, {}, {"samples": 4}):
            with self.subTest(trace=trace), self.assertRaisesRegex(ValueError, "Missing workload trace"):
                self.parse(result | {"workload": result["workload"] | {"trace": trace}})
        result = trial()
        result["workload"]["camera"]["zOffset"] = 1
        with self.assertRaisesRegex(ValueError, "unsupported camera Z offset"):
            self.parse(result)

    def test_nearest_rank_p95_with_outlier(self):
        result = trial()
        plan = PLAN | {"measuredFrames": 20}
        result["plan"] = plan
        result["completedFrames"] = 20
        result["samples"] = [
            {"latencyMS": latency, "preparationMS": 0.7, "gpuMS": 0.4} for latency in (100, *range(19, 0, -1))
        ]
        result["durationsMS"]["measurement"] = 400
        result["timings"].update(
            loopMSPerFrame=20, completionsPerSecond=50, medianLatencyMS=10.5, p95LatencyMS=19, maxLatencyMS=100
        )
        parse_result(json.dumps(result), PROTOCOL, plan, ["--benchmark-trial"])
        result["timings"]["p95LatencyMS"] = 100
        with self.assertRaisesRegex(ValueError, "Inconsistent p95LatencyMS"):
            parse_result(json.dumps(result), PROTOCOL, plan, ["--benchmark-trial"])

    def test_scene_configuration_compatibility(self):
        aquarium = trial()
        aquarium["workload"].update(trace_workload())
        aquarium["workload"]["aquarium"]["trace"] = aquarium_trace()
        ocean = trial()
        ocean["workload"].update(trace_workload())
        ocean["workload"].update(
            scene="ocean-drive",
            aquarium=None,
            oceanDrive={
                "rainMode": "on",
                "weatherSpeed": 1,
                "traffic": True,
                "moonPhaseOverride": 0.5,
                "moonHourAngleOverrideRadians": None,
                "weatherOverride": {"cloudCoverage": 0.25},
                "trace": {
                    "emission": "transport",
                    "roadGlyph": "highlight",
                    "wetnessOverride": 0.5,
                    "roughness": 0.25,
                    "cpuPalms": False,
                    "wind": True,
                    "frozen": False,
                    "visibleRain": True,
                    "nightSkyFill": 0.36,
                    "lampEmission": {"kind": "lambertian"},
                    "lampDiagnostic": None,
                },
            },
        )
        for result, group, key, value in (
            (aquarium, "diagnostics", "directional", 2),
            (aquarium, "trace", "exposureOverride", 1),
            (ocean, "trace", "wetnessOverride", 0.2),
            (ocean, "trace", "roughness", 0.3),
            (ocean, "trace", "wind", False),
            (ocean, "weatherOverride", "cloudCoverage", 0.75),
        ):
            with self.subTest(key=key):
                field = "aquarium" if result is aquarium else "oceanDrive"
                change = copy.deepcopy(result)
                change["workload"][field][group][key] = value
                before, after = ({"result": self.parse(value)} for value in (result, change))
                with self.assertRaisesRegex(ValueError, "effective workload"):
                    require_compatible(before, after)
        change = copy.deepcopy(ocean)
        change["workload"]["oceanDrive"]["moonPhaseOverride"] = 0.25
        with self.assertRaisesRegex(ValueError, "effective workload"):
            require_compatible({"result": self.parse(ocean)}, {"result": self.parse(change)})
        del change["workload"]["oceanDrive"]["moonPhaseOverride"]
        with self.assertRaisesRegex(ValueError, "Missing effective ocean-drive configuration"):
            self.parse(change)

    def test_schema_without_scene_configuration_is_unsupported(self):
        with self.assertRaisesRegex(ValueError, "Unsupported offscreen benchmark protocol"):
            self.parse(trial() | {"schemaVersion": 1})

    def test_retired_disabled_reflection_guide_is_compatible(self):
        before, after = trial(), trial()
        for result in (before, after):
            result["workload"].update(trace_workload())
            result["workload"]["aquarium"]["trace"] = aquarium_trace()
        before["workload"]["trace"]["reflectionHistory"] = False
        require_compatible({"result": self.parse(before)}, {"result": self.parse(after)})
        before["workload"]["trace"]["reflectionHistory"] = True
        with self.assertRaisesRegex(ValueError, "effective workload"):
            require_compatible({"result": self.parse(before)}, {"result": self.parse(after)})
        before["workload"]["trace"]["reflectionHistory"] = "false"
        with self.assertRaisesRegex(ValueError, "Invalid workload trace configuration"):
            self.parse(before)

    def test_firefly_filter_compares_by_effective_state_when_denoising_is_off(self):
        before, after = trial(), trial()
        before["workload"]["trace"] = {"denoise": "off", "fireflyFilter": True}
        after["workload"]["trace"] = {"denoise": "off", "fireflyFilter": False}
        require_compatible({"result": before}, {"result": after})
        before["workload"]["trace"]["denoise"] = after["workload"]["trace"]["denoise"] = "adaptive"
        with self.assertRaisesRegex(ValueError, "effective workload"):
            require_compatible({"result": before}, {"result": after})

    def test_fallback_and_workload_compatibility(self):
        for key, value in (("requestedBackend", "gpu"), ("requestedTechnique", "path-tracing")):
            result = trial()
            result["workload"][key] = value
            with self.assertRaisesRegex(ValueError, "fallback"):
                self.parse(result)
        for section, key, value in (
            ("workload", "seed", 8),
            ("workload", "grid", [360, 113]),
            ("plan", "firstMeasuredFrame", 60),
            ("environment", "os", "different build"),
        ):
            result = trial()
            result[section][key] = value
            with self.assertRaisesRegex(ValueError, "Incompatible"):
                require_compatible({"result": trial()}, {"result": result})

    def test_statistics_and_drift(self):
        def row(label, cost):
            return {"label": label, "result": trial() | {"timings": TIMINGS | {"loopMSPerFrame": cost}}}

        trials = [row("A", 2), row("A", 4), row("A", 6)]
        self.assertEqual(describe(trials)["loopMSPerFrame"], {"mean": 4, "sd": 2, "min": 2, "max": 6})
        self.assertAlmostEqual(percent(10, 11), 10)
        self.assertAlmostEqual(percent(10, 9), -10)
        self.assertIsNone(percent(0, 0))
        scan = scan_summary([row("control", 2), row("r01", 2.5), row("r02", 3), row("control", 2.5)])
        self.assertEqual(scan["controlRangePercent"], 25)
        self.assertAlmostEqual(scan["revisions"][1]["neighborCostDeltaPercent"], 20)
        self.assertEqual(scan["revisions"][1]["bracketingControlsMS"], [2, 2.5])
        self.assertAlmostEqual(scan["revisions"][1]["costVsControlPercent"][0], 20)

    def test_artifact_manifest_and_provenance(self):
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary).resolve()
            write_runtime(directory)
            inputs = {
                "revision": "a" * 40,
                "status": "",
                "sourceHash": "sha",
                "toolchain": {"swift": "version"},
                "buildCommand": ["make"],
            }
            receipt = {
                "artifactSchema": SCHEMA,
                "cacheKey": identity(inputs),
                "inputs": inputs,
                "protocol": PROTOCOL,
                "files": runtime_manifest(directory),
            }
            write_json(directory / "artifact.json", receipt)
            self.assertEqual(validate(directory), receipt)
            (directory / "OceanDrive/test.json").write_text("changed asset")
            with self.assertRaisesRegex(ValueError, "contents|changed"):
                validate(directory)
            receipt["inputs"]["sourceHash"] = "new"
            write_json(directory / "artifact.json", receipt)
            with self.assertRaisesRegex(ValueError, "provenance"):
                validate(directory)

    def test_artifact_reuse_checks_source_and_toolchain(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            repo = root / "repo"
            repo.mkdir()
            (repo / "measure.swift").write_text("original")
            real_run = subprocess.run
            invocations = []

            def fake_run(args, **options):
                if args[0] == "make":
                    output = options["cwd"] / "build"
                    output.mkdir()
                    write_runtime(output)
                    invocations.append(args)
                    return SimpleNamespace(returncode=0)
                return real_run(args, **options)

            def source_git(_repo, *args):
                return {"rev-parse": b"a" * 40, "status": b" M measure.swift\n", "ls-files": b"measure.swift\0"}[
                    args[0]
                ]

            def preserve(version):
                return build_artifact(repo, root / "cache", build_env={}, tools={"swift": version})

            with (
                patch("artifacts.git", side_effect=source_git),
                patch("artifacts.subprocess.run", side_effect=fake_run),
            ):
                first, build = preserve("v1")
                same, reuse = preserve("v1")
                self.assertEqual(first, same)
                self.assertFalse(build["reused"])
                self.assertTrue(reuse["reused"])
                self.assertEqual(reuse["buildSeconds"], 0)
                (repo / "measure.swift").write_text("different measurement code")
                dirty, build = preserve("v1")
                self.assertNotEqual(first, dirty)
                self.assertFalse(build["reused"])
                new_toolchain, build = preserve("v2")
                self.assertNotEqual(dirty, new_toolchain)
                self.assertFalse(build["reused"])
                self.assertEqual(len(invocations), 3)


if __name__ == "__main__":
    unittest.main()
