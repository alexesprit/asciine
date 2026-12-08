# Metal shader compilation (current, legacy macOS 13-14, and ray tracing libraries).
# xcrun needs a full Xcode installation with the Metal toolchain.

METAL_XCRUN ?= xcrun
METAL_DIR := $(SAVER_DIR)/metal
SHADER_DIR := $(SAVER_DIR)/Shaders
GRID_DIR := $(ASCIINE_SRC)/Rendering/Shaders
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

# Match MTLCompileOptions.mathMode = .safe on macOS 15+, and
# fastMathEnabled = false (which also selects precise functions) on 13-14.
$(GRID_OBJECTS): MATH_FLAGS := -fmetal-math-mode=safe -fmetal-math-fp32-functions=fast
$(LEGACY_OBJECTS): MATH_FLAGS := -fmetal-math-mode=safe -fmetal-math-fp32-functions=precise
$(GRID_OBJECTS) $(ASCII_OBJECT): $(METAL_DIR)/%.air: $(ASCIINE_SRC)/%.metal
$(LEGACY_OBJECTS): $(METAL_DIR)/legacy/%.air: $(ASCIINE_SRC)/%.metal
$(GRID_OBJECTS) $(LEGACY_OBJECTS) $(ASCII_OBJECT): $(SHADER_MAKEFILES)
	@mkdir -p $(@D)
	$(METAL_XCRUN) -sdk macosx metal $(METAL_FLAGS) $(MATH_FLAGS) -MMD -MP -MF $@.d -c $(filter %.metal,$^) -o $@

$(SHADER_DIR)/ASCII.metallib: $(ASCII_OBJECT)

define scene_library
$(SHADER_DIR)/$(1)$(2).metallib: $(addprefix $(METAL_DIR)/$(3),Rendering/Shaders/Grid.air $(call scene_units,$(1))) $(call scene_shader_dir,$(1))
endef
$(foreach scene,$(SHADER_SCENES),$(eval $(call scene_library,$(scene))))
$(foreach scene,$(SHADER_SCENES),$(eval $(call scene_library,$(scene),-legacy,legacy/)))

$(SHADER_DIR)/PathTrace.metallib: $(METAL_DIR)/PathTrace.air $(METAL_DIR)/TraceGrid.air

$(METAL_DIR)/PathTrace.air: $(GRID_DIR)/PathTrace.metal $(GRID_DIR)/Grid.h $(GRID_DIR)/DisplayTransfer.h
$(METAL_DIR)/TraceGrid.air: $(GRID_DIR)/Grid.metal $(GRID_DIR)/Grid.h
$(METAL_DIR)/PathTrace.air $(METAL_DIR)/TraceGrid.air: $(SHADER_MAKEFILES)
	@mkdir -p $(@D)
	$(METAL_XCRUN) -sdk macosx metal -target air64-apple-macos14.0 -std=metal3.1 \
		-fmodules-cache-path=$(METAL_DIR)/module-cache-trace -I$(GRID_DIR) -fmetal-math-mode=safe \
		-MMD -MP -MF $@.d -c $(filter %.metal,$^) -o $@

$(SHADER_DIR)/OceanDriveTrace.metallib: $(METAL_DIR)/OceanDriveTrace.air

$(METAL_DIR)/OceanDriveTrace.air: $(ASCIINE_SRC)/OceanDrive/Rendering/TraceShaders/OceanDriveTrace.metal $(GRID_DIR)/Grid.h $(wildcard $(ASCIINE_SRC)/OceanDrive/Rendering/Shaders/*.h) $(SHADER_MAKEFILES)
	@mkdir -p $(@D)
	$(METAL_XCRUN) -sdk macosx metal -target air64-apple-macos14.0 -std=metal3.1 \
		-fmodules-cache-path=$(METAL_DIR)/module-cache-trace -I$(GRID_DIR) -I$(call scene_shader_dir,OceanDrive) \
		-fmetal-math-mode=safe -fmetal-math-fp32-functions=fast -MMD -MP -MF $@.d -c $(filter %.metal,$^) -o $@

$(SHADER_LIBS):
	@mkdir -p $(@D)
	$(METAL_XCRUN) -sdk macosx metallib $(filter %.air,$^) -o $@

-include $(addsuffix .d,$(GRID_OBJECTS) $(LEGACY_OBJECTS) $(ASCII_OBJECT) $(METAL_DIR)/PathTrace.air $(METAL_DIR)/TraceGrid.air $(METAL_DIR)/OceanDriveTrace.air)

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
