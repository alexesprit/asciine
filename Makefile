# Gate all requested goals together so parallel verification shares one build graph.
METAL_VERIFICATION := ci check test-all test-metal test-host check-host check-raytrace check-raytrace-host \
	check-reef check-spheres check-ocean-drive check-image-reference check-visual
METAL_GOALS := $(filter $(METAL_VERIFICATION),$(MAKECMDGOALS))
ifeq ($(METAL_PREFLIGHT),passed)
METAL_GOALS :=
endif

ifneq ($(METAL_GOALS),)
.PHONY: $(MAKECMDGOALS) dispatch-metal-verification
$(MAKECMDGOALS): dispatch-metal-verification

dispatch-metal-verification:
	sh Tools/testing/check-metal.sh
	$(MAKE) METAL_PREFLIGHT=passed $(MAKECMDGOALS)
else

NAME := Asciine
MIN_OS := 13.0
ARCHS ?= arm64
SAVER_BUILD_MODE ?= saver

# Build directory contract:
#   TOOLS_DIR  - standalone developer binaries, staged shaders/assets, and test scratch (always build/)
#   SAVER_DIR  - output directory for the .saver bundle, arch slices, and shader libraries (defaults to BUILD_DIR)
#   ENERGY_DIR - instrumented energy benchmark saver and asciine-benchmark binary
BUILD_DIR ?= build
SAVER_DIR ?= $(BUILD_DIR)
TOOLS_DIR := build
ENERGY_DIR := $(TOOLS_DIR)/energy

SWIFTC := xcrun swiftc -package-name AsciineTests
SWIFT_BUILD := xcrun swift build $(SWIFTPM_FLAGS)
ASCIINE_SRC := Sources/Asciine
OCEAN_RUNTIME := $(ASCIINE_SRC)/OceanDrive/Assets/Runtime
OCEAN_MESHES := $(shell find $(OCEAN_RUNTIME) -type f -name '*.json' | sort)
OCEAN_MESH_DIRS := $(shell find $(OCEAN_RUNTIME) -type d)
INSTALL_DIR := $(HOME)/Library/Screen Savers

.PHONY: all help doctor bootstrap clean

all: saver

include Tools/make/shaders.mk
include Tools/make/tools.mk
include Tools/make/saver.mk
include Tools/make/quality.mk
include Tools/make/testing.mk
include Tools/make/benchmarks.mk
include Tools/make/blender.mk
include Tools/make/distribution.mk

help:
	@printf '%s\n' \
		'Asciine development commands:' \
		'' \
		'Environment:' \
		'  make bootstrap          Install Homebrew dev tools (Brewfile), locked uv dev environment, and Git hooks' \
		'  make doctor             Check required and optional development prerequisites' \
		'  make check-metal-access Check runtime Metal device and command queue access' \
		'  make help               Show this command summary' \
		'' \
		'Development:' \
		'  make run                Build and open the standalone development application (alias: run-standalone)' \
		'  make saver              Build the ad-hoc signed Asciine.saver bundle (ARCHS="arm64 x86_64" for universal)' \
		'  make shaders            Compile all Metal shader libraries' \
		'  make frame              Render a sample offscreen frame to build/frame.png' \
		'  make thumbnail          Regenerate Resources/thumbnail.png and thumbnail@2x.png' \
		'  make clean              Remove build/ outputs and temporary runs; preserve approved references' \
		'' \
		'Code quality:' \
		'  make lint               Run SwiftLint, Ruff, and rumdl checks (read-only)' \
		'  make lint:fix           Apply supported SwiftLint, Ruff, and rumdl fixes, then re-lint' \
		'  make format             Check swift-format, Ruff, and rumdl formatting (read-only)' \
		'  make format:fix         Format Swift, Python, and Markdown files in place' \
		'  make typecheck          Run Pyright on Blender Python scripts' \
		'  make unused             Run Periphery unused-code analysis' \
		'  make hooks              Install Lefthook Git hooks' \
		'' \
		'Verification:' \
		'  make test               Run optimized headless Swift tests' \
		'  make test-metal         Run offscreen Metal GPU integration tests' \
		'  make test-host          Run non-interactive AppKit and packaged saver tests' \
		'  make test-all           Run all non-interactive test suites' \
		'  make ci                 Run non-interactive static analysis, tests, and same-build parity' \
		'  ASCIINE_FOREGROUND_AUTHORIZED=1 make test-foreground  Run foreground smoke tests with the desktop owner’s permission' \
		'  make check-visual       Compare VISUAL_SCENE (default: aquarium) against VISUAL_REFERENCE (default: Tests/visual/reference/<scene>)' \
		'  build/asciine-render snapshot <capture|compare|inspect> ...  Manage captures (see docs/visual-regression.md)' \
		'  make check-reef         Run Aquarium CPU/GPU parity checks' \
		'  make check-spheres      Run Spheres CPU/GPU and spanning parity checks' \
		'  make check-ocean-drive  Run Ocean Drive parity and CLI capture checks' \
		'  make check-raytrace     Run Metal path tracing, preview, and temporal diagnostic checks' \
		'  make check-raytrace-host Run non-interactive packaged saver path-tracing lifecycle checks' \
		'  make check-image-reference Check experimental image sampling, color and presentation' \
		'  make check-snapshot-inspect Run offline snapshot inspection CLI checks' \
		'  make check-weather      Run headless Ocean Drive weather tests' \
		'  make check-traffic      Run headless Ocean Drive traffic tests' \
		'  make check-benchmark    Run offline energy benchmark unit tests' \
		'  make check-performance  Run offline engine benchmark runner tests' \
		'  Tools/performance/benchmark.py --help  Preserve, compare and scan offscreen renderer artifacts' \
		'' \
		'Benchmarks:' \
		'  make fps-snapshot       Build and preserve an instrumented saver for FPS comparison' \
		'  make check-fps FPS_REFERENCE=PATH [FPS_CANDIDATE=PATH] [FPS_WARMUP=5 FPS_DURATION=12 FPS_REPETITIONS=4]  Compare host layer updates' \
		'  make benchmark-tool     Build build/energy/asciine-benchmark' \
		'  make benchmark-saver    Build instrumented build/energy/Asciine.saver' \
		'' \
		'Blender assets (optional — requires Blender):' \
		'  make export-ocean-assets [ASSET=PATH]  Export Ocean Drive .blend asset(s) to runtime JSON' \
		'  make check-ocean-assets                Verify exported JSON freshness, runtime validation, and Blender fixtures' \
		'  make check-ocean-blender               Run Blender compatibility fixtures' \
		'' \
		'Production & distribution:' \
		'  make install            Install built Asciine.saver into ~/Library/Screen Savers/' \
		'  make uninstall          Remove installed Asciine.saver' \
		'  make run-screensaver    Install, select, and start the system screensaver' \
		'  make dmg                Build distributable build/Asciine.dmg'

doctor:
	@sh Tools/testing/doctor.sh

bootstrap:
	@set -eu; \
		if command -v brew >/dev/null 2>&1; then \
			brew bundle --file=Brewfile --no-upgrade; \
		else \
			echo "Homebrew not found; install swiftlint, periphery, lefthook, and uv manually." >&2; \
			exit 1; \
		fi; \
		$(UV) sync --frozen --group dev; \
		if command -v lefthook >/dev/null 2>&1; then \
			lefthook install; \
		fi; \
		$(MAKE) doctor

clean:
	rm -rf $(TOOLS_DIR)

endif
