# CPU and GPU rendering energy benchmark

Run from the repository root in the logged-in user's local macOS Terminal. Use
the same Mac and three physical displays for each backend comparison. The
current CPU backend generates scene geometry, resolves ASCII cells, blurs glow
and packs cells on the CPU. The existing Metal pass and macOS compositing still
use the GPU. The GPU backend uploads simulation state and uses Metal compute
to generate, deform, and light geometry. A Metal render pass projects and
rasterizes it at ASCII-grid resolution. Metal compute reads the depth and
material textures directly for ASCII resolve, glow, and packing.

## Run the suite

Asciine needs to be installed in the user's Screen Savers directory and
already selected as the system saver. Connect all three displays in extended
mode. Keep their arrangement, scaling, refresh, brightness, and HDR settings
fixed. Use AC power and a quiet desktop with a static wallpaper. Keep the same
background workload, power mode, and room conditions across runs. Leave the
keyboard and pointer alone during the measurement windows.

Start from an unlocked desktop. Before the run, set **Wallpaper → Screen
Saver → Start Screen Saver** to **Never** and keep Asciine selected. Set
**Lock Screen → Require password after screen saver begins or display is
turned off** to **5 minutes** so the runner can dismiss each activation
before macOS locks the screen. Check the effective policy with
`sysadminctl -screenLock status`. The tool checks it before the run and again
before activating the saver, in case the setting reverted. Quit System
Settings before starting the benchmark and restore your previous values afterward.

The runner needs the Xcode Command Line Tools and permission to
read and write the user's saver bundle and settings plist. macOS may require
Full Disk Access for the terminal to access another app's container. Native
dismissal needs Accessibility input-posting permission for the terminal.
Administrator authentication is required for `powermetrics`. Run the tool
as the logged-in user so it can use that user's preferences and WindowServer
session. The tool invokes `sudo` for just the power sampler.

```sh
make benchmark-tool
sudo -v
build/energy/asciine-benchmark run --backend gpu --output build/gpu-energy --notes 'AC power, fixed brightness, quiet desktop'
```

The suite defaults to CPU when `--backend` is omitted and retains the
existing idle, Normal 30, Normal 60, Denser 30, Denser 60, and Denser Unlimited
matrix. Results default to a new timestamped directory in `docs/benchmarks/`.
Use `--output` for another new directory. `--preflight` records host/session
checks and tries a single power sample with an existing sudo ticket.
`--verify-only` exercises configuration, native activation, and native
dismissal for the selected active trials without sampling power.

## Run one scenario or compare backends

```sh
build/energy/asciine-benchmark run --mode single --backend gpu --cell-scale 0.5 --fps unlimited \
  --warmup 30 --duration 90 --cooldown 45 --repetitions 3 --output build/gpu-denser-unlimited

build/energy/asciine-benchmark run --mode compare --backends cpu,gpu --cell-scale 0.5 --fps 60 \
  --warmup 60 --duration 125 --cooldown 45 --cooldown-timeout 240 \
  --repetitions 4 --order abba --output build/cpu-gpu-denser-60
```

All durations are in seconds. The defaults are 60 seconds of warm-up, 125
nominal one-second measurement samples, and at least 30 seconds of cooldown.
The cooldown timeout defaults to the cooldown duration plus 150 seconds.
Single and compare default to Normal 30 FPS and accept `--cell-scale 1|0.75|0.5|0.25`.
The legacy `--density normal|denser` maps to `1` and `0.5`. Preserved saver
bundles that report only the legacy density support those two scales.
A repetition is one run of
each selected target in a comparison, or one pass through the matrix in
suite mode. Single and compare also accept any positive integer for `--fps`,
or `unlimited`. The saver uses the requested frame interval, and the reports
show the achieved callback and layer-update rates. Compare defaults to two
repetitions per target and counterbalanced order. The other modes default to
one repetition and forward order.

- `alternating` cycles through the targets in input order each round (ABAB
  for two targets and two repetitions).
- `counterbalanced` rotates the starting target each round (ABBA for two
  targets). With three or more targets, use a multiple of the target count
  for equal representation in each ordinal position. This balances position.
- `abba` requires two targets and an even number of repetitions per target.
  Each two-round block is A, B, B, A.
- `forward` and `reverse` group comparison repetitions by target in input
  order or reverse order. In suite mode the order applies to the active
  scenarios within each pass, with idle first.

### Compare preserved builds

Supply each artifact as `LABEL=BACKEND@PATH`. Omit `@PATH` to use the current
instrumented build. Use `@installed` for an already installed **instrumented**
Asciine bundle. Live runs require an instrumented bundle that reports scene
bindings, the active backend ID, and the effective rendering technique. Older
instrumented bundles that omit technique need compatible instrumentation before
they can verify a live raster energy trial. Existing results remain readable
for offline comparison with missing technique marked as unverified.

```sh
build/energy/asciine-benchmark run --mode compare \
  --backends 'v1=gpu@/path/to/v1/Asciine.saver,v2=gpu@/path/to/v2/Asciine.saver' \
  --density denser --fps 60 --order abba --repetitions 2
```

Build from each historical checkout with `make -B benchmark-saver` and copy
`build/energy/Asciine.saver` to a distinct directory. When present, copy
`Asciine.saver.build.txt` alongside the bundle. Current builds generate this
file with the binary's SHA-256, source commit, Git working tree status,
compiler, flags, and architectures. For older checkouts, you can write the
same metadata at build time. Put the executable SHA-256 in the first field of
the first line. The runner checks that checksum before using the metadata.
For artifacts without a metadata file, the runner still records and verifies
the installed executable hash and leaves source and build provenance
unavailable. The top-level Git record identifies the checkout running the
benchmark tool.

### Comparison protocol

The runner quits System Settings, installs the selected instrumented bundle
temporarily, dismisses any saver activation, and checks that the cached
legacy host has exited. It samples the desktop during cooldown and checks
for runtime telemetry from stale or preview views. Each active trial uses the
status HUD and disables the performance HUD. Every display renders the original
Blue aquarium independently. The runner assigns fixed seeds with the built-in
display first, then in monitor UUID order.
The runner pins rasterization independently of saved settings. It verifies the
effective technique, backend, density, FPS limit, HUD, view count, display mapping,
seeds, and grid dimensions before and during sampling. A telemetry bucket with
mixed techniques cannot verify a raster trial. Grid dimensions must match across
runs of the same scenario. Unexpected, stale, or extra views invalidate a trial.

Benchmark settings pass the fixed Blue workload label, mute flag, and zero
minimum swim height to older comparison artifacts. The runner checks these
fields in telemetry and retains them in run metadata. Historical reports keep
their original workload labels. Use results with matching per-display workloads
when comparing runs.

Cooldown runs before the first trial and between subsequent trials. The
runner samples in four-second blocks and requires two consecutive blocks
with nominal macOS thermal state and any reported thermal pressure. When
temperature is available, block means must agree within 1 °C, and any fan
readings must agree within 150 RPM. After the first stable cooldown, readings
must also be at most 2 °C or 200 RPM above that reference, respectively. With
no temperature readings, the fixed minimum cooldown and nominal-state
checks apply. The runner aborts at the cooldown timeout and saves its status,
samples and session log. Each trial's last two cooldown blocks provide its
nearby idle estimate, independently of the suite's dedicated idle scenario.

Display geometry, scale, refresh rate, power source, and Low Power Mode are
checked during warm-up and sampling. The runner also compares `pmset`
settings and any brightness readings exposed through I/O Registry at trial
boundaries. An empty `brightness.json` means no readings were exposed.
For all displays, set brightness manually, disable automatic brightness,
and keep HDR, power and background activity fixed. Record those settings
and room conditions with `--notes` for later comparisons.

The original bundle and settings are restored on exit, including on Ctrl+C,
SIGTERM, or a recoverable failure. The runner holds a per-user lock during
setup and restoration. Another run or a `config set` command can proceed
once the lock is released. Completed measurements are saved before the
runner attempts to dismiss the saver. If you manually replace the installed
saver during a run, the tool leaves the replacement in place and retains
the original in the recovery directory. The runner prints a recovery directory for
an uncatchable termination such as SIGKILL or a power loss. It contains the
original `Asciine.saver` if the swap took place and the recorded plist path.
Restore the saved settings file to that path, or remove the temporary plist
if `settings-was-absent` exists. The recovery files stay beside the installed
saver. The measurement directory records the installed binary hash.

## Configuration CLI

Use `asciine config show` and `asciine config set` for saver options.
`asciine status` uses the same settings reader (`build/asciine-config`). These
commands build `build/asciine-config` via SwiftPM on demand and target the
installed production screensaver by default (`--env production`). Pass
`--env development` to target the standalone development app's isolated
settings, or `--settings PATH` for an explicit plist file.

```sh
Tools/asciine config show
Tools/asciine config set --backend gpu --density denser --fps 60 --hud on
```

`show` reports the effective configuration, environment, and resolved path. On macOS
14 and later, production uses the `legacyScreenSaver` container's Application
Support directory. When the Asciine settings plist is absent, the CLI reports the saver's defaults. The CLI updates only requested keys and
retains unknown keys, including obsolete audio preferences. It writes the new plist to a sibling
file and atomically replaces the previous file, which the saver's metadata
check detects on its next settings read. Backend, density, FPS limit, and HUD are loaded
when animation starts, so restart the saver after a CLI update.

`make benchmark-tool` builds the benchmark runner (`build/energy/asciine-benchmark`).
`build/energy/asciine-benchmark config verify` checks recent runtime telemetry from the instrumented saver, matched
against the requested configuration. Use `--views` for a standalone check
with a different display count. Benchmark execution requires three displays. The
instrumentation is compiled only by `make benchmark-saver`.

## Reading the output

- `powermetrics.txt` is the original system-wide sampler output. CPU, GPU and
  combined rail estimates are averaged over reported sample durations. The
  combined power column uses the tool's own combined rail figure when it is
  available, often CPU + GPU + ANE. Each of the CPU and GPU rails must have
  at least 120 seconds of readings at the default duration. For a different
  duration the allowance is the smaller of 5 seconds and 5%. Combined energy
  sums only intervals with a combined rail reading. The summary records coverage for each metric, and
  the report shows a combined-power delta only when both runs have complete
  combined rail coverage. Display panel power, external-display
  electricity, and total wall power are outside that figure.
- Hardware active residency is the utilization proxy. CPU cluster and GPU
  active frequency, residency and frequency distributions are retained where
  the host reports them. The raw output preserves individual samples and
  `summary.json` includes time-weighted means for recognized numeric fields.
- The supported samplers vary with hardware and macOS. The runner probes their
  local list and includes thermal and SMC when advertised. Unavailable readings
  are labeled in the report. The current M5 Pro advertises thermal pressure
  but has no SMC sampler for temperature or RPM. Fan speeds or temperatures
  would require a separate compatible sensor source on that host.
- `frames.ndjson` contains approximately one-second timing buckets per native
  saver view. Updates/s counts successful layer submissions. Compositor
  presentation and monitor refresh can differ from the layer update rate.
  Callback timing includes CPU work and Metal waiting, and optional GPU time
  comes from the command buffer timestamps. The report gives mean and maximum
  callback duration and interval, plus mean stage timings. The raw buckets
  contain counts, sums, and maxima, so they cannot provide per-frame percentiles.
- `session.ndjson`, display inventory, measurement window, source
  revision and dirty status, source diff, and tool and installed saver hashes
  record the run conditions. Frame buckets crossing the sampler window are
  excluded from throughput and timing. Power sampling starts after warm-up
  and is separate from cooldown sampling. The observers add a small amount of
  activity, so keep instrumentation consistent. The source diff includes
  changes under `Sources`, `Resources`, `Tools/benchmark`, and to the Makefile.
- `cooldown.json` identifies the stabilization method, sample blocks, and
  timeout status. The raw cooldown power, frame log, and session observations
  are saved separately from the primary samples.
- `summary.json` includes per-view update rates, view count, backend telemetry,
  absolute rail power, and combined energy per rendered update. The last two
  cooldown blocks estimate idle combined power. The report keeps
  idle-adjusted values separate, using `active watts - idle watts` over the
  active sample duration. Energy per update divides combined watts by the
  sum of per-view updates/s. These estimates require complete coverage of
  the corresponding combined rail. Negative idle-adjusted values can occur
  when background power varies.

The comparison report gives time-weighted mean and median power per run, then
summarizes those run-level measurements with an equally weighted mean, median,
and sample standard deviation. Relative differences use the first selected
target as the reference. CPU timing is callback-thread execution time and GPU
timing is command-buffer execution time, weighted by callbacks and timed
submissions within each run. A mean per-view update-rate difference greater
than 5% of the higher rate flags a workload mismatch. Power at different
delivered workloads should be interpreted alongside throughput and energy per
update. Repeated runs are the experimental units, and the report performs no
significance test. Fixed seeds reproduce initial scenes. Simulation follows
elapsed time, so exact frames can differ with callback timing.

Sequential heat and background drift can still affect results. Use matched
conditions and repeat counterbalanced blocks before interpreting small
differences. Suite mode retains the original `report.md` when run once and
writes the extended report to `comparison.md`.

## Compare two previously collected suites

```sh
build/energy/asciine-benchmark compare docs/benchmarks/cpu-energy build/gpu-energy
```

The comparison checks that the active scenarios used matching display
bindings, seeds, grids, and settings. It reports per-view updates per second,
callback-thread CPU time, GPU command buffer time, aggregate updates per
second, rail power, and estimated combined millijoules per update. The energy
estimate divides average combined rail watts by aggregate updates per second
and requires full combined rail coverage. Earlier results labeled `hybrid`
remain accepted and are identified in the report.

`make check-benchmark` runs offline checks using synthetic inputs.

## Check rendering parity and GPU stages

```sh
make build/asciine-render
build/asciine-render --compare
```

The offscreen check compares coverage, material and object IDs, depth, lighting,
glyphs, cell colors, glow, and composited pixels using fixed seeds and simulation
steps for the original aquarium. It allows sparse differences at triangle edges and
material thresholds due to Metal's coverage and interpolation rules. It submits
three independent renderers before waiting and checks normal and dense grids,
thumbnails, and HUD overlays.

Enable **Show performance stats** for the on-screen breakdown. CPU stages use
callback-thread CPU time. Geometry generation excludes the time spent submitting
primitives in the CPU backend, which measures software rasterization and grid
clearing separately. Buffer preparation there includes packing and uploading
cells and glow. For the GPU backend, the CPU breakdown covers the camera update,
scene-state uploads, and HUD text preparation.

Metal timestamps cover fish mesh generation and deformation, reef deformation,
normal calculation and lighting, grid rasterization, ASCII resolve and glow
seeding, HUD and glow post-processing, and final compositing. Only compositing runs on the GPU in the CPU backend.
The command-buffer total is measured independently. The GPU intervals and the
wall time spent waiting for Metal can overlap, so the profiler reports them
separately.

The energy suite keeps this HUD off and retains its existing wall-time fields.
