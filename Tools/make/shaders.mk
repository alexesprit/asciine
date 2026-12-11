# Metal shader compilation (current, legacy macOS 13-14, and ray tracing libraries).
# xcrun needs a full Xcode installation with the Metal toolchain.

METAL_XCRUN ?= xcrun
METAL_DIR := $(SAVER_DIR)/metal
SHADER_DIR := $(SAVER_DIR)/Shaders
GRID_DIR := $(ASCIINE_SRC)/Rendering/Shaders
TRACE_SHADER_DIR := $(ASCIINE_SRC)/Rendering/PathTracing/Shaders
TRACE_OBJECT := $(METAL_DIR)/Rendering/PathTracing/Shaders/PathTrace.air
SHADER_SCENES := Reef Spheres OceanDrive
SCENE_LIBS := $(addprefix $(SHADER_DIR)/,$(addsuffix .metallib,$(SHADER_SCENES)))
SHADER_LIBS := \
	$(SHADER_DIR)/ASCII.metallib \
	$(SCENE_LIBS) \
	$(SCENE_LIBS:.metallib=-legacy.metallib) \
	$(SHADER_DIR)/PathTrace.metallib \
	$(SHADER_DIR)/OceanDriveTrace.metallib
METAL_FLAGS := -target air64-apple-macos$(MIN_OS) -I$(GRID_DIR) -fmodules-cache-path=$(METAL_DIR)/module-cache-macos$(MIN_OS)

scene_shader_dir = $(ASCIINE_SRC)/$(1)/Rendering/Shaders
scene_units = $(patsubst $(ASCIINE_SRC)/%.metal,%.air,$(wildcard $(call scene_shader_dir,$(1))/*.metal))
GRID_UNITS := Rendering/Shaders/Grid.air $(foreach scene,$(SHADER_SCENES),$(call scene_units,$(scene)))
GRID_OBJECTS := $(addprefix $(METAL_DIR)/,$(GRID_UNITS))
LEGACY_OBJECTS := $(addprefix $(METAL_DIR)/legacy/,$(GRID_UNITS))
ASCII_OBJECT := $(METAL_DIR)/ASCII/ASCII.air
SHADER_MAKEFILES := Makefile Tools/make/shaders.mk

# Receipts bind compiler evidence to bytes, not to the tools selected at capture time.
# Link receipts retain each AIR producer, including mixed or unavailable input provenance.
define metal_build_receipt
@set -eu; \
	{ shasum -a 256 "$@"; \
		printf '%s\n' 'Xcode selected at build invocation:'; \
		xcodebuild -version 2>&1 || printf '%s\n' 'Unknown Xcode version'; \
		printf '%s\n' 'Metal $(1) driver:'; \
		$(METAL_XCRUN) -sdk macosx $(1) --version 2>&1 || printf '%s\n' 'Unknown Metal driver version'; \
		for input in $(filter %.air,$^); do \
			printf '\nAIR input: %s\n' "$$input"; \
			digest=$$(shasum -a 256 "$$input" | awk '{print $$1}'); \
			if [ -f "$$input.build.txt" ] && [ "$$(awk 'NR == 1 {print $$1; exit}' "$$input.build.txt")" = "$$digest" ]; then \
				cat "$$input.build.txt"; \
			else \
				printf '%s\n' 'Unknown AIR compiler (missing or mismatched receipt)'; \
			fi; \
		done; \
	} > "$@.build.txt.tmp"; \
	mv "$@.build.txt.tmp" "$@.build.txt"
endef

# Match MTLCompileOptions.mathMode = .safe on macOS 15+, and
# fastMathEnabled = false (which also selects precise functions) on 13-14.
$(GRID_OBJECTS): MATH_FLAGS := -fmetal-math-mode=safe -fmetal-math-fp32-functions=fast
$(LEGACY_OBJECTS): MATH_FLAGS := -fmetal-math-mode=safe -fmetal-math-fp32-functions=precise
$(GRID_OBJECTS) $(ASCII_OBJECT): $(METAL_DIR)/%.air: $(ASCIINE_SRC)/%.metal
$(LEGACY_OBJECTS): $(METAL_DIR)/legacy/%.air: $(ASCIINE_SRC)/%.metal
$(GRID_OBJECTS) $(LEGACY_OBJECTS) $(ASCII_OBJECT): $(SHADER_MAKEFILES)
	@mkdir -p $(@D)
	$(METAL_XCRUN) -sdk macosx metal $(METAL_FLAGS) $(MATH_FLAGS) -MMD -MP -MF $@.d -c $(filter %.metal,$^) -o $@
	$(call metal_build_receipt,metal)

$(SHADER_DIR)/ASCII.metallib: $(ASCII_OBJECT)

define scene_library
$(SHADER_DIR)/$(1)$(2).metallib: $(addprefix $(METAL_DIR)/$(3),Rendering/Shaders/Grid.air $(call scene_units,$(1))) $(call scene_shader_dir,$(1))
endef
$(foreach scene,$(SHADER_SCENES),$(eval $(call scene_library,$(scene))))
$(foreach scene,$(SHADER_SCENES),$(eval $(call scene_library,$(scene),-legacy,legacy/)))

$(SHADER_DIR)/PathTrace.metallib: $(TRACE_OBJECT) $(METAL_DIR)/TraceGrid.air

$(TRACE_OBJECT): $(TRACE_SHADER_DIR)/PathTrace.metal $(GRID_DIR)/Grid.h $(GRID_DIR)/DisplayTransfer.h
$(METAL_DIR)/TraceGrid.air: TRACE_GRID_FLAGS := -DASCIINE_TRACE_GRID
$(METAL_DIR)/TraceGrid.air: $(GRID_DIR)/Grid.metal $(GRID_DIR)/Grid.h
$(TRACE_OBJECT) $(METAL_DIR)/TraceGrid.air: $(SHADER_MAKEFILES)
	@mkdir -p $(@D)
	$(METAL_XCRUN) -sdk macosx metal -target air64-apple-macos14.0 -std=metal3.1 \
		-fmodules-cache-path=$(METAL_DIR)/module-cache-trace -I$(GRID_DIR) -fmetal-math-mode=safe $(TRACE_GRID_FLAGS) \
		-MMD -MP -MF $@.d -c $(filter %.metal,$^) -o $@
	$(call metal_build_receipt,metal)

$(SHADER_DIR)/OceanDriveTrace.metallib: $(METAL_DIR)/OceanDriveTrace.air

$(METAL_DIR)/OceanDriveTrace.air: $(ASCIINE_SRC)/OceanDrive/Rendering/TraceShaders/OceanDriveTrace.metal $(GRID_DIR)/Grid.h $(wildcard $(ASCIINE_SRC)/OceanDrive/Rendering/Shaders/*.h) $(SHADER_MAKEFILES)
	@mkdir -p $(@D)
	$(METAL_XCRUN) -sdk macosx metal -target air64-apple-macos14.0 -std=metal3.1 \
		-fmodules-cache-path=$(METAL_DIR)/module-cache-trace -I$(GRID_DIR) -I$(call scene_shader_dir,OceanDrive) \
		-fmetal-math-mode=safe -fmetal-math-fp32-functions=fast -MMD -MP -MF $@.d -c $(filter %.metal,$^) -o $@
	$(call metal_build_receipt,metal)

$(SHADER_LIBS):
	@mkdir -p $(@D)
	$(METAL_XCRUN) -sdk macosx metallib $(filter %.air,$^) -o $@
	$(call metal_build_receipt,metallib)

-include $(addsuffix .d,$(GRID_OBJECTS) $(LEGACY_OBJECTS) $(ASCII_OBJECT) $(TRACE_OBJECT) $(METAL_DIR)/TraceGrid.air $(METAL_DIR)/OceanDriveTrace.air)

# Standalone developer tools expect Shaders/ beside their binaries in $(TOOLS_DIR).
ifeq ($(SAVER_DIR),$(TOOLS_DIR))
TOOL_SHADERS := $(SHADER_LIBS)
else
TOOL_SHADERS := standalone-shaders
.PHONY: standalone-shaders
standalone-shaders:
	$(MAKE) SAVER_DIR=$(TOOLS_DIR) $(addprefix $(TOOLS_DIR)/Shaders/,$(notdir $(SHADER_LIBS)))
endif

.PHONY: shaders
shaders: $(SHADER_LIBS)
