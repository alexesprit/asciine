import json
from pathlib import Path
import tempfile
import unittest

from benchmark import temporal_summary, validate_temporal
from test_benchmark import PROTOCOL, trace_workload, trial


class TemporalValidationTests(unittest.TestCase):
    def fixture(self, root):
        configurations = []
        for spp in (1, 2, 4):
            for mode in ("off", "bounded"):
                relative = f"frozen/{mode}-{spp}"
                commands = []
                for profile in (False, True):
                    for repetition in range(1, 4):
                        folder = root / relative / f"{str(profile).lower()}-{repetition}"
                        folder.mkdir(parents=True)
                        arguments = ["--benchmark-trial", "--samples", str(spp), "--temporal", mode]
                        if profile:
                            arguments += ["--benchmark-profile"]
                        command = ["/renderer", "raytrace", *arguments]
                        result = trial()
                        result["workload"].update(trace_workload())
                        result["workload"].update(scene="spheres", aquarium=None)
                        result["workload"]["trace"].update(samples=spp, temporal=mode, denoise="off")
                        result["plan"]["profile"] = profile
                        result["arguments"] = arguments
                        result["allocations"] = {"endBytes": 80}
                        if profile:
                            result["stageSamplesMS"] = [{"temporal": 2.0}, {}] if mode == "bounded" else [{}, {}]
                        (folder / "command.json").write_text(json.dumps(command))
                        (folder / "run.log").write_text(json.dumps(result))
                        commands.append(command)
                configurations.append(
                    dict(
                        folder=relative,
                        fixture="frozen",
                        scene="spheres",
                        seed=7,
                        samples=spp,
                        temporal=mode,
                        commands=commands,
                    )
                )
        request = dict(
            protocol=PROTOCOL, measuredFrames=2, warmupFrames=30, prewarmMS=250, configurations=configurations
        )
        path = root / "validation-request.json"
        path.write_text(json.dumps(request))
        return path

    def test_canonical_validation_and_missing_samples(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            request = self.fixture(root)
            validate_temporal(request)
            off = json.loads((root / "frozen/off-1/summary.json").read_text())
            bounded = json.loads((root / "frozen/bounded-1/summary.json").read_text())
            self.assertIsNone(off["temporalMS"])
            self.assertEqual(off["temporalSamples"], 0)
            self.assertEqual(bounded["temporalMS"], 2)
            self.assertEqual(bounded["temporalSamples"], 3)
            self.assertEqual(bounded["profiledFrames"], 6)

    def test_rejects_corrupt_results_before_creating_any_summary(self):
        mutations = {
            "arguments": lambda r: r["arguments"].append("--freeze"),
            "warmup": lambda r: r["plan"].update(warmupFrames=1, firstMeasuredFrame=1),
            "prewarm": lambda r: r["plan"].update(prewarmMS=0),
            "fallback": lambda r: r["workload"].update(effectiveBackend="cpu"),
            "effective_spp": lambda r: r["workload"]["trace"].update(samples=8),
            "temporal_mode": lambda r: r["workload"]["trace"].update(temporal="off"),
            "scene": lambda r: r["workload"].update(scene="ocean-drive"),
            "configuration": lambda r: r["workload"].update(viewport=[1, 1]),
            "device": lambda r: r["environment"].update(deviceRegistryID="99"),
            "os": lambda r: r["environment"].update(os="different"),
            "mean": lambda r: r["timings"].update(gpuMSPerFrame=99),
            "p95": lambda r: r["timings"].update(p95LatencyMS=99),
            "cpu": lambda r: r["timings"].update(threadCPUMSPerFrame=20),
            "latency": lambda r: r["samples"][0].update(gpuMS=10),
            "stage": lambda r: r["stageSamplesMS"][0].update(temporal=-1),
            "unprofiled_stages": lambda r: r.update(stageSamplesMS=[{}, {}]),
        }
        for name, mutate in mutations.items():
            with self.subTest(name=name), tempfile.TemporaryDirectory() as temp:
                root = Path(temp)
                request = self.fixture(root)
                flag = "false" if name == "unprofiled_stages" else "true"
                raw = root / f"frozen/bounded-4/{flag}-3/run.log"
                result = json.loads(raw.read_text())
                mutate(result)
                raw.write_text(json.dumps(result))
                with self.assertRaises((ValueError, KeyError)):
                    validate_temporal(request)
                self.assertEqual(list(root.rglob("summary.json")), [])

    def test_partial_aggregation_has_literal_independent_expectations(self):
        results = []
        for profile in (False, True):
            for _ in range(3):
                result = trial()
                result["completedFrames"] = 4
                result["allocations"] = {"endBytes": 80}
                if profile:
                    result["stageSamplesMS"] = [{"temporal": 2.0}, {}, {"temporal": 4.0}, {}]
                results.append(result)
        summary = temporal_summary(results)
        self.assertEqual(summary["temporalMS"], 3.0)
        self.assertNotEqual(summary["temporalMS"], 1.5)
        self.assertEqual(summary["temporalSamples"], 6)
        self.assertEqual(summary["profiledFrames"], 12)
        for result in results[3:]:
            result["stageSamplesMS"] = [{"temporal": 0.0}, {}, {}, {}]
        zero = temporal_summary(results)
        self.assertEqual(zero["temporalMS"], 0)
        self.assertEqual(zero["temporalSamples"], 3)


if __name__ == "__main__":
    unittest.main()
