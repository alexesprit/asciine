#!/usr/bin/env python3
"""Compare fixed 1, 2, and 4 spp with and without bounded temporal history."""

import argparse
import csv
import hashlib
import json
import math
import os
from pathlib import Path
import platform
import re
from statistics import mean, stdev
import subprocess

from temporal_capture import Capture, EVENTS, Frame, Outcome, count_events
from temporal_metrics import Measurement, measure

FIXTURES = {
    "frozen": "--scene spheres --freeze",
    "animated": "--scene spheres",
    "camera": "--scene spheres --motion-stress camera",
    "fast": "--scene spheres --motion-stress fast",
    "combined": "--scene spheres --motion-stress combined",
    "cut": "--scene spheres --motion-stress cut",
    "noon": "--scene ocean-drive --ocean-time 12:00 --require-assets",
    "wet": "--scene ocean-drive --ocean-time 23:00 --rain-mode on --wetness 1 --require-assets",
    "light-step": "--scene ocean-drive --ocean-time 23:00 --day-at 12 --require-assets",
    "wetting": "--scene ocean-drive --ocean-time 23:00 --rain-mode off --rain-at 8 --sequence-step 0.5 --require-assets",
}


COMMON = ("--mode", "rt4", "--size", "720x450", "--denser", "--time", "7.25", "--bounces", "2")
MIN_FRAMES = {"cut": 13, "light-step": 13, "wetting": 9}
STAGE_DIRS = {"capture": "captures", "benchmark": "timing"}


def command(binary, fixture, spp, seed, denoise="off"):
    return [str(binary.resolve()), "raytrace", *COMMON, "--denoise", denoise, "--samples", str(spp),
            "--seed", str(seed), *FIXTURES[fixture].split()]


def run(folder, cmd):
    folder.mkdir(parents=True, exist_ok=False)
    (folder / "command.json").write_text(json.dumps(cmd, indent=2) + "\n")
    env = {**os.environ, "LC_ALL": "C"}
    env.pop("ASCIINE_OCEAN_NO_TRAFFIC", None)
    with (folder / "run.log").open("w") as log:
        result = subprocess.run(cmd, stdout=log, stderr=subprocess.STDOUT, env=env)
    if result.returncode:
        raise RuntimeError((folder / "run.log").read_text())
    print(folder, flush=True)


def capture(folder, cmd, frames):
    run(folder, cmd + ["--sequence", str(frames), "--diagnostics", str(folder / "grid"),
                       "--out", str(folder / "scene.png")])


def digest(path):
    with path.open("rb") as source:
        return hashlib.file_digest(source, "sha256").hexdigest()


def fingerprint(binary):
    binary = binary.resolve()
    base = binary.parent
    paths = [binary, *sorted((base / "Shaders").glob("*.metallib")),
             *sorted((base / "OceanDrive").rglob("*.json"))]
    return {str(p.relative_to(base)): digest(p) for p in paths}


def artifact_digest(folder):
    entries = [(path.relative_to(folder).as_posix(), digest(path))
               for path in sorted(folder.rglob("*")) if path.is_file()]
    if not entries:
        raise ValueError(f"No artifacts in {folder}")
    return hashlib.sha256(json.dumps(entries).encode()).hexdigest()


def stage_record(output, stage):
    folder = output / STAGE_DIRS[stage]
    receipt = output / f"{stage}-provenance.json"
    if not receipt.exists() and not folder.exists():
        return None
    if not receipt.is_file():
        raise ValueError(f"Missing {stage} provenance in {output}")
    record = json.loads(receipt.read_text())
    if (not isinstance(record, dict) or record.get("version") != 1 or record.get("stage") != stage
            or not record.get("artifacts") or not record.get("device")):
        raise ValueError(f"Incomplete or unsupported {stage} provenance in {output}")
    return record


def verify_artifacts(output, stage, record):
    if artifact_digest(output / STAGE_DIRS[stage]) != record["artifacts"]:
        raise ValueError(f"{stage} artifacts differ from the completed run in {output}")


def check_stages(capture_record, benchmark_record):
    if capture_record is None or benchmark_record is None:
        return
    if any(capture_record[k] != benchmark_record[k] for k in ("renderer", "host", "common")):
        raise ValueError("Capture and benchmark used incompatible renderer builds or execution settings")
    if ("device" in capture_record and "device" in benchmark_record
            and capture_record["device"] != benchmark_record["device"]):
        raise ValueError("Capture and benchmark ran on different Metal devices")
    if (not set(benchmark_record["seeds"]).issubset(capture_record["seeds"])
            or any(capture_record["fixtures"].get(name) != options
                   for name, options in benchmark_record["fixtures"].items())):
        raise ValueError("Benchmark fixtures and seed must match captured configurations")


def execute_stage(args, action):
    stage, output = args.stage, args.output
    other = "benchmark" if stage == "capture" else "capture"
    record = dict(version=1, stage=stage, renderer=fingerprint(args.renderer),
                  host=[platform.node(), platform.platform()], common=list(COMMON),
                  fixtures={name: FIXTURES[name] for name in args.fixtures},
                  seeds=args.seeds, reference_seeds=args.reference_seeds,
                  frames=args.frames if stage == "capture" else args.timing_frames)
    if (output / STAGE_DIRS[stage]).exists():
        raise ValueError(f"{stage} output already exists in {output}")
    peer = stage_record(output, other)
    capture_record, benchmark_record = (record, peer) if stage == "capture" else (peer, record)
    check_stages(capture_record, benchmark_record)
    if peer is not None:
        verify_artifacts(output, other, peer)
    receipt = output / f"{stage}-provenance.json"
    with receipt.open("x") as stream:
        json.dump(record, stream, indent=2)
    action(args)
    if fingerprint(args.renderer) != record["renderer"]:
        raise ValueError(f"Renderer changed during {stage}")
    artifacts = output / STAGE_DIRS[stage]
    devices = set()
    for log in artifacts.rglob("run.log"):
        match = re.search(r"^(.+) RT=", log.read_text(), re.MULTILINE)
        if match is None:
            raise ValueError(f"Missing Metal device in {log}")
        devices.add(match[1])
    if len(devices) != 1:
        raise ValueError(f"Expected one Metal device for {stage}")
    record["device"], = devices
    check_stages(capture_record, benchmark_record)
    record["artifacts"] = artifact_digest(artifacts)
    temporary = receipt.with_suffix(".tmp")
    temporary.write_text(json.dumps(record, indent=2) + "\n")
    temporary.replace(receipt)


def capture_matrix(args):
    for fixture in args.fixtures:
        for seed in args.seeds:
            case = args.output / "captures" / fixture / str(seed)
            base = command(args.renderer, fixture, 64, seed)
            for reference_seed in args.reference_seeds:
                capture(case / f"reference-{reference_seed}",
                        base + ["--reference-spp", "512", "--trace-seed", str(reference_seed)], args.frames)
            for spp in (1, 2, 4):
                for mode in ("off", "bounded"):
                    capture(case / f"{mode}-{spp}", command(args.renderer, fixture, spp, seed)
                            + ["--temporal", mode], args.frames)


def parity(args):
    if args.baseline is None:
        raise ValueError("Pass the renderer built from the merge target via --baseline.")
    binaries = {"baseline": args.baseline, "current": args.renderer}
    builds = {name: fingerprint(binary) for name, binary in binaries.items()}
    assets = [{k: v for k, v in build.items() if k.startswith("OceanDrive/")} for build in builds.values()]

    if not assets[0] or assets[0] != assets[1]:
        raise ValueError("Parity requires matching bundled Ocean Drive assets.")
    for fixture in args.fixtures or ("frozen", "noon", "wet"):
        for denoise in ("off", "adaptive"):
            for spp in (1, 2, 4):
                base = args.output / "parity" / fixture / denoise / str(spp)
                for name, binary in binaries.items():
                    capture(base / name, command(binary, fixture, spp, 7, denoise), 3)
                fields = ("tags.u32", "normal-depth.f32", "cells.rgba8", "attributes.f32", "raw-attributes.f32")
                for i in range(3):
                    for field in fields:
                        frame = f"grid-{i:04}"
                        if (base / "baseline" / frame / field).read_bytes() != (base / "current" / frame / field).read_bytes():
                            raise ValueError(f"Parity difference in {base}/{frame}/{field}")
    if builds != {name: fingerprint(binary) for name, binary in binaries.items()}:
        raise ValueError("Renderer changed during parity verification")
    (args.output / "parity-provenance.json").write_text(json.dumps(builds, indent=2) + "\n")
    print("Bitwise temporal-off parity passed.", flush=True)


def benchmark(args):
    for fixture in args.fixtures:
        for spp in (1, 2, 4):
            order = ("off", "bounded") if spp != 2 else ("bounded", "off")
            for mode in order:
                run(args.output / "timing" / fixture / f"{mode}-{spp}",
                    command(args.renderer, fixture, spp, args.seeds[0]) + ["--temporal", mode, "--benchmark",
                                                               "--benchmark-frames", str(args.timing_frames)])


def frame_signature(meta):
    # Remove output location and sampling controls. All remaining arguments shape the rendered fixture.
    varying = {"--samples", "--temporal", "--reference-spp", "--trace-seed", "--diagnostics", "--out"}
    args = iter(meta["arguments"][2:])
    fixture = []
    for option in args:
        if option in varying:
            next(args)
        elif option != "--fresh-only":
            fixture.append(option)
    return tuple(meta[k] for k in ("cols", "rows", "width", "height", "scene", "sceneSeed", "frame", "camera", "device")), fixture


def checked_capture(series, frame, *, fixture, seed, trace_seed, samples, mode, device, signature=None):
    folder = series / f"grid-{frame:04}"
    capture = Capture(folder)
    meta = capture.meta
    if (meta["device"] != device or meta["arguments"] != json.loads((series / "command.json").read_text())
            or (meta["scene"], meta["sceneSeed"], meta["traceSeed"], meta["frame"],
                meta["samples"], meta["temporal"], meta["freshOnly"])
            != (FIXTURES[fixture].split()[1], seed, trace_seed, frame, samples, mode, False)
            or (signature is not None and frame_signature(meta) != signature)):
        raise ValueError(f"Incompatible configuration or frame in {folder}")
    return capture


def ratio(total, count):
    return total / count if count else math.nan


def rmse(squared, count):
    return math.sqrt(ratio(squared, count))


def score_case(case, record, region, quality, frames):
    fixture, seed = case.parent.name, int(case.name)
    configurations = [(f"{mode}-{spp}", mode, spp) for spp in (1, 2, 4) for mode in ("off", "bounded")]
    totals = {name: Measurement() for name, _, _ in configurations}
    history = {name: dict.fromkeys(Outcome, 0) for name, _, _ in configurations}
    previous = {}
    prior_ref = None
    nframes = record["frames"]
    device = record["device"]
    for frame in range(nframes):
        signature = None
        references = []
        for trace_seed in record["reference_seeds"]:
            capture = checked_capture(case / f"reference-{trace_seed}", frame, fixture=fixture, seed=seed,
                                      trace_seed=trace_seed, samples=512, mode="off", device=device, signature=signature)
            signature = frame_signature(capture.meta)
            references.append(capture.frame())
        first = references[0]
        if any(reference.tags != first.tags for reference in references[1:]):
            raise ValueError(f"Reference coverage differs in {case} frame {frame}")
        reference = Frame(first.tags, first.glyphs, [mean(values) for values in zip(
            *(entry.luminance for entry in references), strict=True)])
        for name, mode, spp in configurations:
            capture = checked_capture(case / name, frame, fixture=fixture, seed=seed,
                                      trace_seed=seed, samples=spp, mode=mode, device=device, signature=signature)
            current = capture.frame()
            cols = capture.meta["cols"]
            predicate = None if region is None else lambda i, tag: region(i % cols, i // cols, tag)
            values = measure(current, reference, previous.get(name), prior_ref, predicate)
            totals[name].add(values)
            previous[name] = current
            counts = count_events(capture.temporal_layers().events) if mode == "bounded" else {}
            outcomes = {outcome: sum(count for event, count in counts.items() if event.outcome == outcome)
                        for outcome in Outcome}
            for outcome in Outcome:
                history[name][outcome] += outcomes[outcome]
            frames.append(dict(fixture=fixture, seed=seed, mode=name, frame=frame,
                               covered=values.covered, rmse=rmse(values.squared_error, values.covered),
                               partially_limited=outcomes[Outcome.PARTIAL],
                               fully_rejected=outcomes[Outcome.REJECTED],
                               **{f"event_{reason}": sum(counts.get((reason, outcome), 0) for outcome in Outcome)
                                  for reason in EVENTS}))
        prior_ref = reference
    for name, values in totals.items():
        outcomes = history[name]
        traced = sum(outcomes.values())
        quality.append(dict(
            fixture=fixture, seed=seed, mode=name, frames=nframes,
            rmse=rmse(values.squared_error, values.covered),
            signed_luminance=ratio(values.signed_error, values.covered),
            extra_glyph_flips=ratio(values.extra_glyph_flips, values.stable_glyphs),
            tag_change_rmse=rmse(values.tag_change_squared, values.tag_changes), tag_change_cells=values.tag_changes,
            residual_step_rms=rmse(values.residual_step_squared, values.stable_tags),
            signed_lag=ratio(values.signed_lag, values.changed_lighting),
            region_rmse=rmse(values.region_squared, values.region_cells), region_cells=values.region_cells,
            partial_fraction=ratio(outcomes[Outcome.PARTIAL], traced),
            rejected_fraction=ratio(outcomes[Outcome.REJECTED], traced),
        ))


def timing_summary(log, measured_frames, mode):
    trials = {}
    expected = {(flag, trial) for flag in ("false", "true") for trial in (1, 2, 3)}
    for line in log.read_text().splitlines():
        if not line.startswith("profile="):
            continue
        trial = dict(re.findall(r"(\w+)=([^\s]+)", line))
        key = (trial["profile"], int(trial["trial"]))
        if key not in expected or key in trials or int(trial["n"]) != measured_frames:
            raise ValueError(f"Unexpected benchmark trial in {log}")
        trials[key] = trial
    if trials.keys() != expected:
        raise ValueError(f"Incomplete timing trials in {log}")

    def values(flag, key):
        data = [float(trial[key]) for (profile, _), trial in trials.items() if profile == flag]
        if any(not math.isfinite(value) or value < 0 for value in data):
            raise ValueError(f"Invalid {key} timing data in {log}")
        return data

    gpu = values("false", "gpu")
    profiles = [trial for (flag, _), trial in trials.items() if flag == "true"]
    if mode == "off":
        temporal = 0
    else:
        temporal = mean(values("true", "temporal")) if all("temporal" in trial for trial in profiles) else math.nan
    return dict(gpu_ms=mean(gpu), gpu_sd=stdev(gpu), fps=mean(values("false", "fps")),
                allocated_bytes=round(mean(values("false", "alloc"))), temporal_ms=temporal)


def write_csv(path, rows):
    if rows or path.exists():
        with path.open("w", newline="") as out:
            if rows:
                writer = csv.DictWriter(out, fieldnames=list(rows[0]))
                writer.writeheader()
                writer.writerows(rows)


def score(args):
    quality, frames, timing = [], [], []
    captured = stage_record(args.output, "capture")
    benchmarked = stage_record(args.output, "benchmark")
    check_stages(captured, benchmarked)
    if captured is None and benchmarked is None:
        raise ValueError(f"No completed comparison in {args.output}")
    region = None
    if args.region or args.region_tag:
        tags = set(args.region_tag or ())
        left, top, right, bottom = args.region or (0, 0, math.inf, math.inf)

        def region(x, y, tag):
            return left <= x < right and top <= y < bottom and (not tags or tag in tags)

    if captured is not None:
        verify_artifacts(args.output, "capture", captured)
        for fixture in captured["fixtures"]:
            for seed in captured["seeds"]:
                score_case(args.output / "captures" / fixture / str(seed), captured, region, quality, frames)
    if benchmarked is not None:
        verify_artifacts(args.output, "benchmark", benchmarked)
        for fixture in benchmarked["fixtures"]:
            for spp in (1, 2, 4):
                for temporal in ("off", "bounded"):
                    mode = f"{temporal}-{spp}"
                    log = args.output / "timing" / fixture / mode / "run.log"
                    timing.append(dict(fixture=fixture, mode=mode,
                                       **timing_summary(log, benchmarked["frames"], temporal)))
    write_csv(args.output / "quality.csv", quality)
    write_csv(args.output / "frames.csv", frames)
    write_csv(args.output / "timing.csv", timing)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("stage", choices=("capture", "benchmark", "score", "parity"))
    parser.add_argument("output", type=Path)
    parser.add_argument("--renderer", type=Path, default=Path("build/asciine-render"))
    parser.add_argument("--baseline", type=Path)
    parser.add_argument("--fixtures", nargs="+", choices=FIXTURES)
    parser.add_argument("--seeds", type=int, nargs="+", default=[7, 23])
    parser.add_argument("--reference-seeds", type=int, nargs="+", default=[271828, 314159])
    parser.add_argument("--frames", type=int, default=36)
    parser.add_argument("--timing-frames", type=int, default=156)
    parser.add_argument("--region", type=int, nargs=4, metavar=("LEFT", "TOP", "RIGHT", "BOTTOM"))
    parser.add_argument("--region-tag", type=lambda s: int(s, 0), action="append")
    args = parser.parse_args()
    if args.fixtures and len(set(args.fixtures)) != len(args.fixtures):
        parser.error("Choose each fixture at most once.")
    if args.stage in STAGE_DIRS and any(not 0 <= seed < 2**32 for seed in (*args.seeds, *args.reference_seeds)):
        parser.error("Seeds must fit in an unsigned 32-bit integer.")
    if args.stage == "capture":
        args.fixtures = args.fixtures or list(FIXTURES)
        minimum = max(MIN_FRAMES.get(fixture, 2) for fixture in args.fixtures)
        if not minimum <= args.frames <= 120:
            parser.error(f"Use {minimum}–120 frames for the selected fixtures.")
        if (len(set(args.seeds)) != len(args.seeds) or len(set(args.reference_seeds)) != len(args.reference_seeds)
                or set(args.reference_seeds) & set(args.seeds)):
            parser.error("Use unique candidate seeds and independent reference seeds.")
    if args.stage == "benchmark":
        args.fixtures = args.fixtures or ["animated", "camera", "noon", "wet"]
        args.seeds = args.seeds[:1]
        if set(MIN_FRAMES) & set(args.fixtures):
            parser.error("Cut, clock and rain transitions require the capture stage.")
        if not 1 <= args.timing_frames <= 10_000:
            parser.error("Use 1–10,000 benchmark frames.")
    if args.stage == "parity" and set(args.fixtures or ()) & MIN_FRAMES.keys():
        parser.error("Cut, clock and rain transitions require the capture stage.")
    if args.region:
        left, top, right, bottom = args.region
        if not (0 <= left < right and 0 <= top < bottom):
            parser.error("Use a nonempty region with nonnegative grid coordinates.")
    if args.stage != "score":
        if args.region or args.region_tag:
            parser.error("Region filters apply to the score stage.")
        args.output = args.output.resolve()
        args.output.mkdir(parents=True, exist_ok=True)
    try:
        if args.stage in STAGE_DIRS:
            execute_stage(args, {"capture": capture_matrix, "benchmark": benchmark}[args.stage])
        elif args.stage == "score":
            score(args)
        else:
            parity(args)
    except (OSError, RuntimeError, ValueError) as error:
        parser.exit(1, f"{error}\n")


if __name__ == "__main__":
    main()
