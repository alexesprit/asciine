# Headless, Metal, host, ray-tracing, scene parity, and visual regression verification.

SWIFT_TEST_PATH := $(TOOLS_DIR)/swift-tests
SWIFT_TEST_CONFIGURATION := release
SWIFT_TEST := xcrun swift test --scratch-path $(SWIFT_TEST_PATH) -c $(SWIFT_TEST_CONFIGURATION)
METAL_TEST_SHADERS ?= $(abspath $(SHADER_DIR))
VISUAL_SCENE ?= aquarium
VISUAL_REFERENCE ?= Tests/visual/reference/$(VISUAL_SCENE)

define run_visual_check
	@set -eu; \
		case "$(1)" in aquarium|spheres|ocean-drive) ;; \
			*) echo 'VISUAL_SCENE must be aquarium, spheres, or ocean-drive.' >&2; exit 1 ;; esac; \
		if [ ! -f "$(2)/manifest.json" ]; then \
			printf '%s\n' "Missing visual reference manifest: $(2)/manifest.json" >&2; \
			echo 'Obtain an approved $(1) capture, or set VISUAL_REFERENCE=/path/to/complete/capture. See docs/visual-regression.md.' >&2; \
			exit 1; \
		fi; \
		mkdir -p $(TOOLS_DIR); \
		run=$$(mktemp -d $(TOOLS_DIR)/visual.XXXXXX); \
		$(TOOLS_DIR)/asciine-render snapshot capture "$$run/candidate" "$$(git describe --always --dirty)" --scene "$(1)"; \
		$(TOOLS_DIR)/asciine-render snapshot compare "$(2)" "$$run/candidate" "$$run/report"
endef

.PHONY: ci test test-metal test-host test-foreground test-all check check-host check-selection check-weather check-traffic check-benchmark check-performance
.PHONY: raytrace check-raytrace check-raytrace-host check-temporal-tools check-reef check-spheres check-ocean-drive check-snapshot-inspect check-image-reference check-visual

# Build native artifacts in parallel (honoring -j), then run verification stages sequentially
# so the SwiftPM scratch directory and shader staging in this worktree never race.
ci:
	$(MAKE) shaders saver $(TOOLS_DIR)/asciine-host $(TOOLS_DIR)/asciine-render $(TOOLS_DIR)/asciine-config $(TOOLS_DIR)/asciine-lifecycle-check
	$(MAKE) -j1 lint format typecheck unused check-performance test-all check-raytrace check-reef check-spheres check-ocean-drive check-snapshot-inspect check-image-reference

test: $(TOOLS_DIR)/asciine-config
	env -u ASCIINE_RUN_HOST -u ASCIINE_RUN_METAL -u ASCIINE_RENDER_BIN \
		ASCIINE_CONFIG_BIN="$(abspath $(TOOLS_DIR)/asciine-config)" $(SWIFT_TEST)

test-all: shaders
	$(MAKE) -j1 test
	$(MAKE) -j1 test-metal
	$(MAKE) -j1 test-host

GGX_PROBE := $(TOOLS_DIR)/test-shaders/GGXProbe.metallib

$(METAL_DIR)/GGXProbe.air: Tests/AsciineMetalTests/Rendering/GGXProbe.metal $(SHADER_MAKEFILES) Tools/make/testing.mk
	@mkdir -p $(@D)
	$(METAL_XCRUN) -sdk macosx metal -target air64-apple-macos14.0 -std=metal3.1 \
		-fmetal-math-mode=safe -fmodules-cache-path=$(METAL_DIR)/module-cache-trace -I$(TRACE_SHADER_DIR) -I$(GRID_DIR) \
		-MMD -MP -MF $@.d -c $< -o $@

-include $(METAL_DIR)/GGXProbe.air.d

$(GGX_PROBE): $(METAL_DIR)/GGXProbe.air
	@mkdir -p $(@D)
	$(METAL_XCRUN) -sdk macosx metallib $< -o $@

test-metal: shaders $(GGX_PROBE)
	ASCIINE_GGX_PROBE="$(abspath $(GGX_PROBE))" sh Tools/testing/run-integration.sh AsciineMetalTests "$(SWIFT_TEST_PATH)" "$(SWIFT_TEST_CONFIGURATION)" "$(METAL_TEST_SHADERS)"

check-benchmark:
	$(SWIFT_TEST) --filter BenchmarkTests

check-performance:
	python3 -m unittest discover -s Tools/performance

check-selection: $(TOOLS_DIR)/asciine-config
	ASCIINE_CONFIG_BIN="$(abspath $(TOOLS_DIR)/asciine-config)" $(SWIFT_TEST) --filter SelectionTests

check-traffic:
	$(SWIFT_TEST) --filter TrafficTests

check-weather:
	$(SWIFT_TEST) --filter WeatherTests

check-temporal-tools:
	$(SWIFT_TEST) --filter TemporalDiagnosticsTests

check: check-selection check-host

# Keep native preferences, the shared-world registry and bundle loading in subprocesses.
check-host: $(SAVER) $(TOOLS_DIR)/asciine-host $(TOOLS_DIR)/asciine-lifecycle-check
	sh Tools/testing/check-packaged-host.sh "$(abspath $(SAVER))"

test-host:
	$(MAKE) -j1 check-host check-raytrace-host
	sh Tools/testing/run-integration.sh AsciineHostTests "$(SWIFT_TEST_PATH)" "$(SWIFT_TEST_CONFIGURATION)" "$(METAL_TEST_SHADERS)"

test-foreground:
	@test "$$ASCIINE_FOREGROUND_AUTHORIZED" = 1 || { \
		echo 'Foreground tests can take focus and capture the pointer. With the desktop owner’s permission, run ASCIINE_FOREGROUND_AUTHORIZED=1 make test-foreground.' >&2; exit 1; }
	$(MAKE) $(TOOLS_DIR)/asciine-lifecycle-check
	sh Tools/testing/check-packaged-host.sh --foreground

raytrace: $(TOOLS_DIR)/asciine-render $(TOOLS_DIR)/asciine-host | $(TOOL_SHADERS)

check-raytrace-host: $(SAVER) $(TOOLS_DIR)/asciine-host $(TOOLS_DIR)/asciine-lifecycle-check
	sh Tools/testing/check-packaged-host.sh "$(abspath $(SAVER))" --path-tracing

check-raytrace: raytrace check-temporal-tools
	$(TOOLS_DIR)/asciine-render raytrace --check
	$(TOOLS_DIR)/asciine-render raytrace --check-preview
	sh Tools/testing/run-integration.sh AsciineCLITests.RaytraceCaptureCLITests "$(SWIFT_TEST_PATH)" "$(SWIFT_TEST_CONFIGURATION)" "$(abspath $(TOOLS_DIR)/asciine-render)"

check-reef: $(TOOLS_DIR)/asciine-render
	$(TOOLS_DIR)/asciine-render --scene aquarium --compare

check-ocean-drive: $(TOOLS_DIR)/asciine-render
	$(TOOLS_DIR)/asciine-render --scene ocean-drive --compare
	sh Tools/testing/run-integration.sh AsciineCLITests.OceanCaptureCLITests "$(SWIFT_TEST_PATH)" "$(SWIFT_TEST_CONFIGURATION)" "$(abspath $(TOOLS_DIR)/asciine-render)"

check-image-reference: $(TOOLS_DIR)/asciine-render
	sh Tools/testing/run-integration.sh AsciineCLITests.ImageReferenceCLITests "$(SWIFT_TEST_PATH)" "$(SWIFT_TEST_CONFIGURATION)" "$(abspath $(TOOLS_DIR)/asciine-render)"

check-snapshot-inspect: $(TOOLS_DIR)/asciine-render
	sh Tools/testing/run-integration.sh AsciineCLITests.SnapshotInspectCLITests "$(SWIFT_TEST_PATH)" "$(SWIFT_TEST_CONFIGURATION)" "$(abspath $(TOOLS_DIR)/asciine-render)"

check-spheres: $(TOOLS_DIR)/asciine-render
	$(TOOLS_DIR)/asciine-render --scene spheres --compare

check-visual: $(TOOLS_DIR)/asciine-render
	$(call run_visual_check,$(VISUAL_SCENE),$(VISUAL_REFERENCE))
