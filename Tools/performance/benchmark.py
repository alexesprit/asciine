#!/usr/bin/env python3
"""Preserve Asciine renderer artifacts and run serial offscreen trials."""

import argparse
from contextlib import contextmanager
import fcntl
import json
import math
import os
from pathlib import Path
import statistics
import subprocess
import sys
import tempfile
import time

from artifacts import build_artifact, check_protocol, command, environment, git, toolchain, validate, write_json

ROOT = Path(__file__).resolve().parents[2]
OUTPUT = ROOT / "build/performance"
FIXTURES = {
    "aquarium-cpu": ["--mode", "cpu", "--scene", "aquarium", "--time-of-day", "12:00", "--freeze"],
    "ocean-raster": [
        "--mode",
        "raster",
        "--scene",
        "ocean-drive",
        "--time-of-day",
        "00:00",
        "--moon-phase",
        "0.52",
        "--rain-mode",
        "on",
    ],
    "spheres-trace": [
        "--mode",
        "path-tracing",
        "--scene",
        "spheres",
        "--freeze",
        "--camera-motion",
        "rotation",
        "--samples",
        "4",
        "--bounces",
        "2",
        "--trace-seed",
        "7",
        "--denoise",
        "adaptive",
        "--temporal",
        "bounded",
    ],
}
COMMON = [
    "--size",
    "1080x680",
    "--scale",
    "1",
    "--cell-scale",
    "0.5",
    "--glyph-style",
    "classic",
    "--seed",
    "7",
    "--time",
    "7.25",
]
METRICS = (
    "loopMSPerFrame",
    "processCPUMSPerFrame",
    "threadCPUMSPerFrame",
    "gpuMSPerFrame",
    "preparationMSPerFrame",
    "medianLatencyMS",
    "p95LatencyMS",
    "maxLatencyMS",
    "completionsPerSecond",
)
DURATIONS = ("entryToTarget", "prewarm", "prewarmInitialization", "initialization", "warmup", "measurement")
# Allow a microsecond for converting the Metal host-clock endpoints.
GPU_CLOCK_PRECISION_MS = 0.001
# Darwin process CPU accounting uses microsecond-valued user and system times.
CPU_CLOCK_PRECISION_MS = 0.01
# Older schema 2 results did not record the time spent bracketing the CPU reads.
LEGACY_CPU_BRACKETING_MS = 1.0


@contextmanager
def measurement_lock():
    path = Path(f"/tmp/asciine-offscreen-performance-{os.getuid()}.lock")
    descriptor = os.open(path, os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
    try:
        try:
            fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError as error:
            raise ValueError(f"Another offscreen benchmark owns {path}; retry when it finishes.") from error
        # A running child inherits the lock, so killing the runner cannot release it early.
        yield descriptor
    finally:
        os.close(descriptor)


def frame_count(workload, profile):
    short = profile == "quick"
    return (30 if short else 120) if workload == "aquarium-cpu" else (120 if short else 360)


def blocks(count):
    return ["ABBA" if index % 2 == 0 else "BAAB" for index in range(count)]


def measured_plan(settings, profile, frames=None):
    return {
        "firstWarmupFrame": 0,
        "warmupFrames": settings.warmup,
        "firstMeasuredFrame": settings.warmup,
        "measuredFrames": frames or settings.frames or frame_count(settings.workload, profile),
        "prewarmMS": settings.prewarm_ms,
        "profile": settings.stages,
    }


def number(value, *, positive=False):
    return type(value) in (int, float) and math.isfinite(value) and (value > 0 if positive else value >= 0)


def parse_result(raw, protocol, plan, arguments):
    result = json.loads(raw)
    check_protocol(result)
    if any(result.get(key) != protocol[key] for key in ("schemaVersion", "measurementVersion")):
        raise ValueError("Executable trial protocol differs from its provenance")
    count = plan["measuredFrames"]
    if (
        result.get("status") != "completed"
        or count <= 0
        or result.get("completedFrames") != count
        or result.get("plan") != plan
        or result.get("arguments") != arguments
        or len(result.get("samples", [])) != count
    ):
        raise ValueError("Incomplete trial or unexpected arguments, frame counts or indices")
    workload = result["workload"]
    if (
        workload["effectiveBackend"] != workload["requestedBackend"]
        or workload["effectiveTechnique"] != workload["requestedTechnique"]
        or workload["effectiveBackend"] not in ("cpu", "gpu")
        or workload["effectiveTechnique"] not in ("rasterization", "path-tracing")
        or (workload["effectiveTechnique"] == "path-tracing" and workload["effectiveBackend"] != "gpu")
    ):
        raise ValueError("Unexpected backend or technique fallback")
    for key in (
        "scene",
        "viewport",
        "grid",
        "cellPixels",
        "cellScale",
        "glyphStyle",
        "seed",
        "initialSeconds",
        "clock",
        "simulationStepSeconds",
        "camera",
        "trace",
        "oceanDrive",
        "aquarium",
        "outputFormat",
    ):
        if key not in workload:
            raise ValueError(f"Missing workload field {key}")
    uses_trace = workload["effectiveTechnique"] == "path-tracing"
    if not uses_trace and workload["camera"].get("zOffset", 0) != 0:
        raise ValueError("Raster trial recorded an unsupported camera Z offset")
    for scene, key, fields in (
        (
            "ocean-drive",
            "oceanDrive",
            (
                "rainMode",
                "weatherSpeed",
                "traffic",
                "moonPhaseOverride",
                "moonHourAngleOverrideRadians",
                "weatherOverride",
                "trace",
            ),
        ),
        ("aquarium", "aquarium", ("diagnostics", "trace")),
    ):
        configuration = workload[key]
        if workload["scene"] == scene:
            if not isinstance(configuration, dict) or any(field not in configuration for field in fields):
                raise ValueError(f"Missing effective {scene} configuration")
            trace_fields = {
                "aquarium": (
                    "showsTransportBackdrop",
                    "absorption",
                    "exposureOverride",
                    "scatteringOverride",
                    "keySideOverride",
                    "fill",
                    "pigments",
                ),
                "ocean-drive": (
                    "emission",
                    "roadGlyph",
                    "wetnessOverride",
                    "roughness",
                    "cpuPalms",
                    "wind",
                    "frozen",
                    "visibleRain",
                    "nightSkyFill",
                    "lampEmission",
                    "lampDiagnostic",
                ),
            }[scene]
            validate_trace_config(configuration["trace"], uses_trace, trace_fields, f"{scene} trace")
        elif configuration is not None:
            raise ValueError(f"Unexpected {scene} configuration")
    trace = workload["trace"]
    validate_trace_config(
        trace,
        uses_trace,
        (
            "samples",
            "bounces",
            "seed",
            "temporal",
            "freshOnly",
            "progressive",
            "denoise",
            "areaSampling",
            "multipleImportance",
            "fireflyFilter",
            "outputTransform",
        ),
        "workload trace",
    )
    if uses_trace and (
        any(type(trace[key]) is not int or trace[key] < 0 for key in ("samples", "bounces", "seed"))
        or trace["samples"] == 0
        or any(
            type(trace[key]) is not bool for key in ("freshOnly", "progressive", "multipleImportance", "fireflyFilter")
        )
        # Historical results may still report the retired reflection guide.
        or ("reflectionHistory" in trace and type(trace["reflectionHistory"]) is not bool)
        or any(
            not isinstance(trace[key], str) or not trace[key]
            for key in ("temporal", "denoise", "areaSampling", "outputTransform")
        )
    ):
        raise ValueError("Invalid workload trace configuration")
    timings = result["timings"]
    for key in METRICS:
        if not number(timings.get(key), positive=key not in ("processCPUMSPerFrame", "threadCPUMSPerFrame")):
            raise ValueError(f"Missing or invalid {key}")
    for key in DURATIONS:
        if not number(result["durationsMS"].get(key), positive=key == "measurement"):
            raise ValueError(f"Missing or invalid duration {key}")
    samples = result["samples"]
    for sample in samples:
        if (
            not all(number(sample.get(key), positive=True) for key in ("latencyMS", "gpuMS", "preparationMS"))
            or sample["preparationMS"] > sample["latencyMS"]
        ):
            raise ValueError("Invalid frame sample")
    elapsed_ms = result["durationsMS"]["measurement"]
    latency = sorted(sample["latencyMS"] for sample in samples)
    expected = {
        "loopMSPerFrame": elapsed_ms / count,
        "completionsPerSecond": count / (elapsed_ms / 1000),
        "gpuMSPerFrame": statistics.fmean(sample["gpuMS"] for sample in samples),
        "preparationMSPerFrame": statistics.fmean(sample["preparationMS"] for sample in samples),
        "medianLatencyMS": statistics.median(latency),
        "p95LatencyMS": latency[count - count // 20 - 1],
        "maxLatencyMS": latency[-1],
    }
    # Full-precision JSON still permits ordinary floating-point reduction differences.
    for key, value in expected.items():
        if not math.isclose(timings[key], value, rel_tol=1e-9, abs_tol=1e-9):
            raise ValueError(f"Inconsistent {key} for raw samples or measurement duration (check units)")
    # GPU execution can begin before draw() returns, so preparation is part of the bound.
    if any(sample["gpuMS"] > sample["latencyMS"] + GPU_CLOCK_PRECISION_MS for sample in samples):
        raise ValueError("GPU command duration exceeds serialized frame latency")
    # The latency intervals are disjoint and use the same wall clock as the loop.
    if math.fsum(latency) > elapsed_ms + 2 * math.ulp(elapsed_ms):
        raise ValueError("Summed serialized frame latency exceeds measured loop duration")
    bracket_ms = result["durationsMS"].get("cpuClockBracketing", LEGACY_CPU_BRACKETING_MS)
    if not number(bracket_ms):
        raise ValueError("Invalid CPU clock bracketing duration")
    thread_ms = timings["threadCPUMSPerFrame"] * count
    process_ms = timings["processCPUMSPerFrame"] * count
    if thread_ms > elapsed_ms + bracket_ms + CPU_CLOCK_PRECISION_MS:
        raise ValueError("Calling-thread CPU time exceeds elapsed wall time and clock bracketing")
    if thread_ms > process_ms + CPU_CLOCK_PRECISION_MS:
        raise ValueError("Calling-thread CPU time exceeds process CPU time")
    stages = result.get("stageSamplesMS")
    if plan["profile"]:
        if (
            not isinstance(stages, list)
            or len(stages) != count
            or any(
                not isinstance(frame, dict) or not all(key and number(value) for key, value in frame.items())
                for frame in stages
            )
        ):
            raise ValueError("Invalid stage records: expected one object of available nonnegative timings per frame")
    elif stages is not None:
        raise ValueError("Unexpected stage records in an unprofiled trial")
    device = result["environment"]
    if not all(isinstance(device.get(key), str) and device[key] for key in ("device", "deviceRegistryID", "os")):
        raise ValueError("Missing machine or device identity")
    return result


def validate_trace_config(value, uses_trace, fields, name):
    if uses_trace:
        if not isinstance(value, dict) or any(field not in value for field in fields):
            raise ValueError(f"Missing {name} configuration")
    elif value is not None:
        raise ValueError(f"Unexpected {name} configuration for rasterization")


def signature(trial):
    current = trial["result"]
    workload = current["workload"]
    trace = workload.get("trace")
    if isinstance(trace, dict):
        trace = dict(trace)
        # Older artifacts recorded a disabled reflection guide and the requested firefly filter.
        if trace.get("reflectionHistory") is False:
            trace.pop("reflectionHistory")
        if trace.get("denoise") == "off" and "fireflyFilter" in trace:
            trace["fireflyFilter"] = False
        workload = {**workload, "trace": trace}
    return (
        current["measurementVersion"],
        current["plan"],
        workload,
        {key: current["environment"][key] for key in ("deviceRegistryID", "device", "os")},
    )


def require_compatible(before, after):
    if signature(before) != signature(after):
        raise ValueError("Incompatible measurement semantics, device, frame plan or effective workload")


def validate_temporal(request_path):
    """Validate fresh temporal trials with the canonical contract, then save summaries.

    Expectations are supplied by orchestration, never inferred from trial output.
    Summaries become trusted for offline scoring only when the enclosing temporal
    provenance hashes the request, raw results, commands and summaries together.
    """
    request = json.loads(request_path.read_text())
    root = request_path.parent
    summaries = []
    references = {}
    count = request["measuredFrames"]
    if count <= 0 or not request["configurations"]:
        raise ValueError("Expected a nonempty temporal matrix")
    for configuration in request["configurations"]:
        folder = root / configuration["folder"]
        if not folder.resolve().is_relative_to(root.resolve()):
            raise ValueError("Temporal configuration escapes the timing directory")
        results = []
        if len(configuration["commands"]) != 6:
            raise ValueError("Expected three unprofiled and three profiled temporal trials")
        for index, command_line in enumerate(configuration["commands"]):
            profile = index >= 3
            trial_folder = folder / f"{str(profile).lower()}-{index % 3 + 1}"
            if json.loads((trial_folder / "command.json").read_text()) != command_line:
                raise ValueError("Temporal command differs from the orchestration request")
            plan = {
                "firstWarmupFrame": 0,
                "warmupFrames": request["warmupFrames"],
                "firstMeasuredFrame": request["warmupFrames"],
                "measuredFrames": count,
                "prewarmMS": request["prewarmMS"],
                "profile": profile,
            }
            result = parse_result((trial_folder / "run.log").read_text(), request["protocol"], plan, command_line[2:])
            allocation = result["allocations"]["endBytes"]
            if type(allocation) is not int or allocation < 0:
                raise ValueError("Invalid end-of-trial Metal allocation count")
            workload = result["workload"]
            trace = workload["trace"]
            if (
                workload["scene"] != configuration["scene"]
                or workload["seed"] != configuration["seed"]
                or workload["effectiveBackend"] != "gpu"
                or workload["effectiveTechnique"] != "path-tracing"
                or trace["samples"] != configuration["samples"]
                or trace["temporal"] != configuration["temporal"]
                or trace["seed"] != configuration["seed"]
                or trace["denoise"] != "off"
            ):
                raise ValueError("Temporal trial does not match the requested effective configuration")
            # Canonical compatibility includes the complete effective workload, device
            # identity/OS and plan. Only profiling, spp and temporal mode intentionally
            # differ within a fixture's matrix.
            normalized = result | {
                "plan": plan | {"profile": False},
                "workload": workload | {"trace": trace | {"samples": 1, "temporal": "off"}},
            }
            row = {"result": normalized}
            fixture = configuration["fixture"]
            if fixture in references:
                require_compatible(references[fixture], row)
            else:
                references[fixture] = row
            results.append(result)
        summaries.append((folder, temporal_summary(results)))
    # Do not produce a success summary until the entire matrix passes.
    for folder, summary in summaries:
        write_json(folder / "summary.json", summary)
    print(f"Canonical validation passed for {6 * len(summaries)} temporal trials")


def temporal_summary(results):
    """Aggregate already validated, equally sized temporal trials."""
    unprofiled, profiled = results[:3], results[3:]
    temporal = [frame["temporal"] for result in profiled for frame in result["stageSamplesMS"] if "temporal" in frame]
    return {
        "validation": "canonical-structured-v1",
        "measuredFrames": unprofiled[0]["completedFrames"],
        "gpuMS": statistics.fmean(r["timings"]["gpuMSPerFrame"] for r in unprofiled),
        "gpuSD": statistics.stdev(r["timings"]["gpuMSPerFrame"] for r in unprofiled),
        "fps": statistics.fmean(r["timings"]["completionsPerSecond"] for r in unprofiled),
        "allocatedBytes": round(statistics.fmean(r["allocations"]["endBytes"] for r in unprofiled)),
        "temporalMS": statistics.fmean(temporal) if temporal else None,
        "temporalSamples": len(temporal),
        "profiledFrames": sum(r["completedFrames"] for r in profiled),
    }


def percent(before, after):
    return None if before == 0 else (after / before - 1) * 100


def metrics(trials):
    return {key: statistics.mean(t["result"]["timings"][key] for t in trials) for key in METRICS}


def describe(trials):
    result = {}
    for key in METRICS:
        values = [t["result"]["timings"][key] for t in trials]
        result[key] = {
            "mean": statistics.mean(values),
            "sd": statistics.stdev(values) if len(values) > 1 else None,
            "min": min(values),
            "max": max(values),
        }
    return result


def scan_summary(rows):
    key = "loopMSPerFrame"
    controls = [(index, row["result"]["timings"][key]) for index, row in enumerate(rows) if row["label"] == "control"]
    revisions = [(index, row) for index, row in enumerate(rows) if row["label"] != "control"]
    previous = None
    transitions = []
    for index, row in revisions:
        value = row["result"]["timings"][key]
        bracket = [max(item for item in controls if item[0] < index), min(item for item in controls if item[0] > index)]
        low, high = sorted(point[1] for point in bracket)
        transitions.append(
            {
                "label": row["label"],
                "loopMSPerFrame": value,
                "neighborCostDeltaPercent": percent(previous, value) if previous is not None else None,
                "bracketingControlsMS": [low, high],
                "costVsControlPercent": [percent(high, value), percent(low, value)],
            }
        )
        previous = value
    return {
        "controls": [value for _, value in controls],
        "controlRangePercent": percent(min(value for _, value in controls), max(value for _, value in controls)),
        "revisions": transitions,
    }


def machine():
    power = subprocess.run(["pmset", "-g", "batt"], capture_output=True, text=True)
    return {"loadAverage": os.getloadavg(), "power": power.stdout.strip() or None}


class Run:
    def __init__(self, output, lock, settings, custom):
        self.output = output
        self.lock = lock
        self.settings = settings
        self.workload = custom or COMMON + FIXTURES[settings.workload]
        self.count = 0

    def trial(self, artifact, receipt, label, plan):
        self.count += 1
        path = self.output / f"{self.count:03d}-{label}"
        arguments = [
            "--benchmark-trial",
            "--benchmark-warmup",
            str(plan["warmupFrames"]),
            "--benchmark-frames",
            str(plan["measuredFrames"]),
            "--benchmark-prewarm-ms",
            str(plan["prewarmMS"]),
            *(["--benchmark-profile"] if plan["profile"] else []),
            *self.workload,
        ]
        started = time.monotonic()
        env = environment()
        with path.with_suffix(".json").open("w") as stdout, path.with_suffix(".stderr").open("w") as stderr:
            process = subprocess.run(
                [str(artifact / "asciine-render"), "raytrace", *arguments],
                cwd=artifact,
                env=env,
                stdout=stdout,
                stderr=stderr,
                timeout=self.settings.timeout,
                pass_fds=(self.lock,),
            )
        elapsed = time.monotonic() - started
        if process.returncode:
            raise ValueError(f"Trial exited {process.returncode}; see {path.with_suffix('.stderr')}")
        result = parse_result(path.with_suffix(".json").read_text(), receipt["protocol"], plan, arguments)
        row = {
            "label": label,
            "artifact": str(artifact),
            "artifactKey": receipt["cacheKey"],
            "elapsedSeconds": elapsed,
            "raw": path.with_suffix(".json").name,
            "loadAverage": os.getloadavg(),
            "result": result,
        }
        print(f"{label:>8}  {result['timings']['loopMSPerFrame']:.4f} ms/completion  ({elapsed:.2f}s)", flush=True)
        return row

    def compare(self, artifacts, receipts, order, plan, same=False):
        if same and receipts[0]["files"] != receipts[1]["files"]:
            raise ValueError("A/A requires matching executable, shader and runtime asset contents")
        groups = []
        for block in order:
            rows = []
            for label in block:
                index = "AB".index(label)
                row = self.trial(artifacts[index], receipts[index], label, plan)
                if groups or rows:
                    require_compatible(groups[0][0] if groups else rows[0], row)
                rows.append(row)
            groups.append(rows)
        rows = [trial for group in groups for trial in group]
        a, b = ([trial for trial in rows if trial["label"] == label] for label in "AB")

        def deltas(group):
            before, after = (metrics([trial for trial in group if trial["label"] == label]) for label in "AB")
            return {key: percent(before[key], after[key]) for key in METRICS if key != "completionsPerSecond"}

        references = [metrics([row for row in group if row["label"] == "A"])["loopMSPerFrame"] for group in groups]
        return {
            "order": order,
            "aa": same,
            "trials": trial_index(rows),
            "A": describe(a),
            "B": describe(b),
            "costDeltaPercent": deltas(rows),
            "completionRateDeltaPercent": percent(
                metrics(a)["completionsPerSecond"], metrics(b)["completionsPerSecond"]
            ),
            "blockDeltasPercent": [deltas(group) for group in groups],
            "referenceBlockMeansMS": references,
            "referenceDriftPercent": percent(min(references), max(references)) if len(references) > 1 else None,
        }

    def screen(self, artifacts, receipts, plan, every):
        rows = []

        def measure(index, label):
            row = self.trial(artifacts[index], receipts[index], label, plan)
            if rows:
                require_compatible(rows[0], row)
            rows.append(row)

        measure(0, "control")
        for index in range(len(artifacts)):
            measure(index, f"r{index + 1:02}")
            if (index + 1) % every == 0 or index == len(artifacts) - 1:
                measure(0, "control")
        return scan_summary(rows) | {"trials": trial_index(rows)}


def trial_index(rows):
    return [
        {key: value for key, value in row.items() if key != "result"}
        | {"environment": row["result"]["environment"], "timings": row["result"]["timings"]}
        for row in rows
    ]


def revisions(repo, arguments):
    if len(arguments) == 1 and ".." in arguments[0] and "..." not in arguments[0]:
        first, last = arguments[0].split("..")
        if not first or not last:
            raise ValueError("Supply both endpoints as BASE..TIP")
        path = git(repo, "rev-list", "--first-parent", "--reverse", "--end-of-options", f"{first}..{last}").decode()
        base = git(repo, "rev-parse", "--verify", "--end-of-options", first + "^{commit}").decode().strip()
        if not path or git(repo, "rev-parse", "--verify", path.splitlines()[0] + "^1").decode().strip() != base:
            raise ValueError("Scan range must follow the tip's first-parent ancestry")
        return [base, *path.splitlines()]
    return arguments


def run(settings, custom):
    started = time.monotonic()
    report = {}
    cache = OUTPUT / "artifacts"
    if settings.action == "preserve":
        path, build = build_artifact(settings.repo.resolve(), cache, settings.revision)
        print(json.dumps(build), file=sys.stderr)
        print(path)
        return
    OUTPUT.mkdir(parents=True, exist_ok=True)
    output = Path(tempfile.mkdtemp(prefix="run-", dir=OUTPUT))
    print(output, flush=True)
    report["kind"] = settings.action
    report["machineBeforeBuild"] = machine()
    try:
        if settings.action == "compare" or settings.artifacts:
            artifacts = [Path(item).resolve() for item in settings.inputs]
            builds = []
        else:
            repo = settings.repo.resolve()
            build_env = environment()
            build_env["DEVELOPER_DIR"] = (
                os.environ.get("DEVELOPER_DIR") or command(["xcode-select", "-p"]).decode().strip()
            )
            tools = toolchain(build_env)
            artifacts, builds = [], []
            for commit in revisions(repo, settings.inputs):
                artifact, build = build_artifact(repo, cache, commit, build_env=build_env, tools=tools)
                artifacts.append(artifact)
                builds.append(build | {"artifact": str(artifact), "revision": commit})
        if len(artifacts) < 2:
            raise ValueError("Supply at least two revisions or artifacts")
        receipts = [validate(path) for path in artifacts]
        report["artifacts"] = [
            {"path": str(path), **receipt} for path, receipt in zip(artifacts, receipts, strict=True)
        ]
        report["builds"] = builds
        report["buildSeconds"] = sum(item["buildSeconds"] for item in builds)
        report["preparationSeconds"] = time.monotonic() - started
        for left, right in getattr(settings, "confirm", []):
            if not (1 <= left < right <= len(artifacts)) or right != left + 1:
                raise ValueError("--confirm uses one-based adjacent revision indices")
        with measurement_lock() as lock:
            report["machineBeforeTrials"] = machine()
            runner = Run(output, lock, settings, custom)
            begin = time.monotonic()
            if settings.action == "compare":
                plan = measured_plan(settings, settings.profile)
                repeats = settings.blocks or (1 if settings.profile == "quick" else 2)
                report["comparison"] = runner.compare(artifacts, receipts, blocks(repeats), plan, settings.aa)
                report["comparisonSeconds"] = time.monotonic() - begin
                result = report["comparison"]
                delta = result["costDeltaPercent"]["loopMSPerFrame"]
                label = "preliminary" if settings.profile == "quick" else "interpret with block and control variability"
                print(f"B vs A  {delta:+.2f}% completion cost ({label})")
                for block, deltas in zip(result["order"], result["blockDeltasPercent"], strict=True):
                    print(f"{block}  loop {deltas['loopMSPerFrame']:+.2f}%, GPU {deltas['gpuMSPerFrame']:+.2f}%")
            else:
                report["screen"] = runner.screen(
                    artifacts, receipts, measured_plan(settings, "quick"), settings.control_every
                )
                report["screenSeconds"] = time.monotonic() - begin
                print(f"Screening control range  {report['screen']['controlRangePercent']:.2f}%")
                for revision in report["screen"]["revisions"]:
                    adjacent = revision["neighborCostDeltaPercent"]
                    low, high = revision["costVsControlPercent"]
                    neighbor = "start" if adjacent is None else f"{adjacent:+.2f}% vs previous"
                    print(f"{revision['label']}  {neighbor}, {low:+.2f}% to {high:+.2f}% vs bracketing controls")
                report["confirmations"] = []
                for left, right in settings.confirm:
                    begin = time.monotonic()
                    confirm = runner.compare(
                        [artifacts[left - 1], artifacts[right - 1]],
                        [receipts[left - 1], receipts[right - 1]],
                        blocks(2),
                        measured_plan(settings, "standard", settings.confirm_frames),
                    )
                    report["confirmations"].append(
                        {
                            "indices": [left, right],
                            "seconds": time.monotonic() - begin,
                            **confirm,
                        }
                    )
                report["confirmationSeconds"] = sum(item["seconds"] for item in report["confirmations"])
            report["machineAfterTrials"] = machine()
    except (ValueError, OSError, subprocess.SubprocessError, KeyError, TypeError) as error:
        report["error"] = str(error)
        raise
    finally:
        report["overallSeconds"] = time.monotonic() - started
        write_json(output / "report.json", report)


def bounded(low, high):
    def parse(value):
        integer = int(value)
        if not low <= integer <= high:
            raise argparse.ArgumentTypeError(f"expected {low}–{high}")
        return integer

    return parse


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    actions = cli.add_subparsers(dest="action", required=True)
    temporal = actions.add_parser("validate-temporal", help="validate a temporal matrix request and save summaries")
    temporal.add_argument("request", type=Path)
    preserve = actions.add_parser("preserve", help="build or reuse a standalone renderer artifact")
    preserve.add_argument("--repo", type=Path, default=ROOT)
    preserve.add_argument("--revision", help="build a clean Git revision; defaults to the working tree")
    compare = actions.add_parser("compare", help="compare two preserved artifacts")
    compare.add_argument("inputs", metavar="ARTIFACT", nargs=2)
    compare.add_argument("--profile", choices=("quick", "standard", "thorough"), default="quick")
    compare.add_argument("--aa", action="store_true", help="require identical executable, shader and asset bytes")
    compare.add_argument("--blocks", type=bounded(1, 40), help="explicit number of independent blocks for thorough")
    scan = actions.add_parser("scan", help="screen a first-parent range or an ordered list")
    scan.add_argument("inputs", metavar="REVISION", nargs="+")
    scan.add_argument("--repo", type=Path, default=ROOT)
    scan.add_argument("--artifacts", action="store_true", help="treat inputs as already-preserved artifact paths")
    scan.add_argument("--control-every", type=bounded(1, 100), default=3)
    scan.add_argument(
        "--confirm",
        action="append",
        nargs=2,
        type=int,
        default=[],
        metavar=("BEFORE", "AFTER"),
        help="confirm a selected adjacent pair of one-based screening indices",
    )
    scan.add_argument("--confirm-frames", type=bounded(1, 10_000))
    for parser in (compare, scan):
        parser.add_argument("--workload", choices=FIXTURES, default="aquarium-cpu")
        parser.add_argument("--frames", type=bounded(1, 10_000))
        parser.add_argument("--warmup", type=bounded(0, 10_000), default=30)
        parser.add_argument("--prewarm-ms", type=bounded(0, 10_000), default=250)
        parser.add_argument("--timeout", type=bounded(1, 3600), default=120)
    compare.add_argument("--stages", action="store_true", help="run a separate diagnostic comparison with counters")
    scan.set_defaults(stages=False)
    arguments = sys.argv[1:]
    custom = []
    if "--" in arguments:
        index = arguments.index("--")
        custom, arguments = arguments[index + 1 :], arguments[:index]
    settings = cli.parse_args(arguments)
    if custom:
        if settings.action != "compare" or settings.frames is None:
            cli.error("Custom renderer arguments after -- require compare and an explicit --frames.")
        if any(arg.startswith("--benchmark") or arg in ("--window", "--soak", "--diagnostics") for arg in custom):
            cli.error("Pass measurement settings to the runner, and use offscreen workloads.")
    if getattr(settings, "blocks", None) is not None and settings.profile != "thorough":
        cli.error("--blocks requires --profile thorough.")
    try:
        if settings.action == "validate-temporal":
            validate_temporal(settings.request)
        else:
            run(settings, custom)
    except (ValueError, OSError, subprocess.SubprocessError, KeyError, TypeError) as error:
        cli.exit(1, f"Offscreen benchmark failed: {error}\n")


if __name__ == "__main__":
    main()
