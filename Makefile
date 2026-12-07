NAME      := Asciine
BUILD_DIR ?= build
SAVER     := $(BUILD_DIR)/$(NAME).saver
SAVER_BINARY := $(SAVER)/Contents/MacOS/$(NAME)
MIN_OS    := 13.0
ARCHS     ?= arm64
SWIFTC    := xcrun swiftc -package-name AsciineTests
SWIFT_BUILD := xcrun swift build $(SWIFTPM_FLAGS)
SAVER_BUILD_MODE ?= saver

ASCIINE_SRC  := Sources/Asciine
OCEAN_RUNTIME := $(ASCIINE_SRC)/OceanDrive/Assets/Runtime
BLENDER ?= /Applications/Blender.app/Contents/MacOS/Blender
BLENDER_ASSETS = BLENDER="$(BLENDER)" python3 -B -m Tools.blender.cli
OCEAN_BLENDER_FIXTURES = python3 -B Tests/cli/ocean_blender.py "$(BLENDER)"
OCEAN_MESHES := $(shell find $(OCEAN_RUNTIME) -type f -name '*.json' | sort)
OCEAN_MESH_DIRS := $(shell find $(OCEAN_RUNTIME) -type d)
TOOL_OCEAN_MESHES := $(patsubst $(OCEAN_RUNTIME)/%,build/OceanDrive/%,$(OCEAN_MESHES))
SCENE_SOURCES := $(shell find $(addprefix $(ASCIINE_SRC)/,Reef Spheres OceanDrive) -name '*.swift' | sort)
LIFECYCLE_SOURCES := $(SCENE_SOURCES) $(wildcard $(ASCIINE_SRC)/Rendering/*.swift $(ASCIINE_SRC)/Rendering/PathTracing/*.swift $(ASCIINE_SRC)/ASCII/*.swift $(ASCIINE_SRC)/Host/*.swift)
CLI_SOURCES := $(wildcard Tools/cli/*.swift) $(ASCIINE_SRC)/Host/FrameLimit.swift $(ASCIINE_SRC)/Rendering/RenderBackend.swift $(ASCIINE_SRC)/Rendering/CellScale.swift $(ASCIINE_SRC)/Rendering/GlyphStyle.swift
CONFIG_SOURCES := $(CLI_SOURCES) $(ASCIINE_SRC)/OceanDrive/World/OceanDriveClock.swift $(ASCIINE_SRC)/Rendering/RenderConfiguration.swift Tools/config/main.swift
BENCHMARK_SOURCES := $(CLI_SOURCES) $(wildcard Tools/benchmark/*.swift) $(ASCIINE_SRC)/Host/BenchmarkReef.swift
SWIFT_PATHS := Sources Tools Package.swift $(wildcard Tests/*Tests)
SWIFT_TEST_PATH := build/swift-tests
SWIFT_TEST_CONFIGURATION := release
SWIFT_TEST := xcrun swift test --scratch-path $(SWIFT_TEST_PATH) -c $(SWIFT_TEST_CONFIGURATION)
SWIFTFORMAT := xcrun swift-format
SWIFTLINT = swiftc=$$(xcrun --find swiftc) && TOOLCHAIN_DIR="$${swiftc%/usr/bin/swiftc}" swiftlint
INSTALL_DIR := $(HOME)/Library/Screen Savers

.PHONY: all saver install uninstall run run-standalone run-screensaver check thumbnail frame promo zip dmg clean benchmark-saver benchmark-tool check-benchmark check-visual
.PHONY: test test-metal test-host test-all shaders check-host check-selection check-weather check-traffic check-reef fps-snapshot check-fps check-spheres check-ocean-drive check-snapshot-inspect
.PHONY: ci lint lint\:fix format format\:fix unused hooks
.PHONY: swiftpm-refresh

all: saver

ci: lint format unused test-all check-raytrace check-raytrace-host check-reef check-visual check-spheres check-ocean-drive check-snapshot-inspect

test:
	$(SWIFT_TEST)

test-all: shaders
	$(MAKE) test
	$(MAKE) test-metal
	$(MAKE) test-host

METAL_TEST_SHADERS ?= $(abspath $(SHADER_DIR))
test-metal: shaders
	sh Tools/testing/run-integration.sh AsciineMetalTests "$(SWIFT_TEST_PATH)" "$(SWIFT_TEST_CONFIGURATION)" "$(METAL_TEST_SHADERS)"

check-benchmark:
	$(SWIFT_TEST) --filter BenchmarkTests

check-selection:
	$(SWIFT_TEST) --filter SelectionTests

check-traffic:
	$(SWIFT_TEST) --filter TrafficTests

check-weather:
	$(SWIFT_TEST) --filter WeatherTests

lint:
	$(SWIFTLINT) lint --strict --quiet --no-cache $(SWIFT_PATHS)

lint\:fix:
	$(SWIFTLINT) lint --fix --no-cache $(SWIFT_PATHS)
	$(MAKE) lint

format:
	$(SWIFTFORMAT) lint --strict --recursive $(SWIFT_PATHS)

format\:fix:
	$(SWIFTFORMAT) format --in-place --recursive $(SWIFT_PATHS)

hooks:
	lefthook install

# Index the render graph with instrumentation so Periphery sees both kinds of engine callers.
unused:
	@mkdir -p build
	@set -e; scan=$$(mktemp -d build/periphery.XXXXXX); \
		trap 'rm -rf "$$scan"' EXIT; \
		index() { $(SWIFTC) -swift-version 5 -module-cache-path build/periphery-module-cache \
			-index-store-path "$$scan/index" -index-ignore-system-modules "$$@"; }; \
		ASCIINE_SWIFTPM_MODE=render $(SWIFT_BUILD) --disable-index-store --scratch-path "$$scan/swiftpm" \
			--product asciine-render -Xswiftc -enable-testing -Xswiftc -DASCIINE_ENERGY_BENCHMARK \
			-Xswiftc -index-store-path -Xswiftc "$$PWD/$$scan/index" -Xswiftc -index-ignore-system-modules; \
		index -module-name AsciineConfig -o "$$scan/config" $(CONFIG_SOURCES); \
		index -module-name AsciineBenchmark -D ASCIINE_ENERGY_BENCHMARK -o "$$scan/benchmark" $(BENCHMARK_SOURCES); \
		index -module-name AsciineHost -o "$$scan/host" $(wildcard Tools/host/*.swift) $(ASCIINE_SRC)/Rendering/DisplayLayout.swift; \
		index -module-name AsciineDMG -o "$$scan/dmg" Tools/dmg/main.swift; \
		printf '{"indexstores":["%s/index"],"plists":["Resources/Info.plist"],"test_targets":[],"xibs":[],"xcdatamodels":[],"xcmappingmodels":[]}\n' \
			"$$scan" > "$$scan/project.json"; \
		periphery scan --generic-project-config "$$scan/project.json" --retain-objc-annotated \
			--retain-encodable-properties --retain-equatable-properties --disable-update-check --strict

# xcrun needs a full Xcode installation with the Metal toolchain.
METAL_XCRUN ?= xcrun
METAL_DIR := $(BUILD_DIR)/metal
SHADER_DIR := $(BUILD_DIR)/Shaders
GRID_DIR := $(ASCIINE_SRC)/Rendering/Shaders
SHADER_SCENES := Reef Spheres OceanDrive
SCENE_LIBS := $(addprefix $(SHADER_DIR)/,$(addsuffix .metallib,$(SHADER_SCENES)))
SHADER_LIBS := $(SHADER_DIR)/ASCII.metallib $(SCENE_LIBS) $(SCENE_LIBS:.metallib=-legacy.metallib) $(SHADER_DIR)/PathTrace.metallib $(SHADER_DIR)/OceanDriveTrace.metallib
METAL_FLAGS := -target air64-apple-macos$(MIN_OS) -I$(GRID_DIR) -fmodules-cache-path=$(METAL_DIR)/module-cache

scene_shader_dir = $(ASCIINE_SRC)/$(1)/Rendering/Shaders
scene_units = $(patsubst $(ASCIINE_SRC)/%.metal,%.air,$(wildcard $(call scene_shader_dir,$(1))/*.metal))
GRID_UNITS := Rendering/Shaders/Grid.air $(foreach scene,$(SHADER_SCENES),$(call scene_units,$(scene)))
GRID_OBJECTS := $(addprefix $(METAL_DIR)/,$(GRID_UNITS))
LEGACY_OBJECTS := $(addprefix $(METAL_DIR)/legacy/,$(GRID_UNITS))
ASCII_OBJECT := $(METAL_DIR)/ASCII/ASCII.air

# Match MTLCompileOptions.mathMode = .safe on macOS 15+, and
# fastMathEnabled = false (which also selects precise functions) on 13–14.
$(GRID_OBJECTS): MATH_FLAGS := -fmetal-math-mode=safe -fmetal-math-fp32-functions=fast
$(LEGACY_OBJECTS): MATH_FLAGS := -fmetal-math-mode=safe -fmetal-math-fp32-functions=precise
$(GRID_OBJECTS) $(ASCII_OBJECT): $(METAL_DIR)/%.air: $(ASCIINE_SRC)/%.metal
$(LEGACY_OBJECTS): $(METAL_DIR)/legacy/%.air: $(ASCIINE_SRC)/%.metal
$(GRID_OBJECTS) $(LEGACY_OBJECTS) $(ASCII_OBJECT): Makefile
	@mkdir -p $(@D)
	$(METAL_XCRUN) -sdk macosx metal $(METAL_FLAGS) $(MATH_FLAGS) -MMD -MP -MF $@.d -c $(filter %.metal,$^) -o $@

$(SHADER_DIR)/ASCII.metallib: $(ASCII_OBJECT)

define scene_library
$(SHADER_DIR)/$(1)$(2).metallib: $(addprefix $(METAL_DIR)/$(3),Rendering/Shaders/Grid.air $(call scene_units,$(1))) $(call scene_shader_dir,$(1))
endef
$(foreach scene,$(SHADER_SCENES),$(eval $(call scene_library,$(scene))))
$(foreach scene,$(SHADER_SCENES),$(eval $(call scene_library,$(scene),-legacy,legacy/)))

$(SHADER_LIBS):
	@mkdir -p $(@D)
	$(METAL_XCRUN) -sdk macosx metallib $(filter %.air,$^) -o $@

-include $(addsuffix .d,$(GRID_OBJECTS) $(LEGACY_OBJECTS) $(ASCII_OBJECT))

# Standalone executable targets live in build/ even when the saver uses a custom BUILD_DIR.
ifeq ($(BUILD_DIR),build)
TOOL_SHADERS := $(SHADER_LIBS)
else
TOOL_SHADERS := standalone-shaders
.PHONY: standalone-shaders
standalone-shaders:
	$(MAKE) BUILD_DIR=build $(addprefix build/Shaders/,$(notdir $(SHADER_LIBS)))
endif

shaders: $(SHADER_LIBS)

saver: $(SAVER)

benchmark-saver:
	$(MAKE) -B saver BUILD_DIR=build/energy SAVER_BUILD_MODE=energy

	@{ set -e; shasum -a 256 build/energy/Asciine.saver/Contents/MacOS/Asciine; \
	   git rev-parse HEAD; \
	   printf '%s\n' 'Working tree status (empty means clean)'; \
	   git status --porcelain; \
	   printf '%s\n' 'Build: ASCIINE_SWIFTPM_MODE=energy $(SWIFT_BUILD) -c release --product AsciineEngine' \
	       'Swift define: ASCIINE_ENERGY_BENCHMARK' \
	       'Architectures: $(ARCHS)' 'Minimum macOS: $(MIN_OS)'; \
	   $(SWIFTC) --version; } > build/energy/Asciine.saver.build.txt

benchmark-tool: build/energy/asciine-benchmark

build/asciine-config: Makefile $(CONFIG_SOURCES)
	@mkdir -p $(@D)
	$(SWIFTC) -O -swift-version 5 -module-cache-path $(@D)/asciine-config-module-cache -o $@ $(filter %.swift,$^)

build/energy/asciine-benchmark: Makefile $(BENCHMARK_SOURCES)
	@mkdir -p $(@D)
	$(SWIFTC) -O -swift-version 5 -D ASCIINE_ENERGY_BENCHMARK -module-cache-path $(@D)/module-cache -o $@ $(filter %.swift,$^)

# The bundle loader resolves AsciineView by name, so the archive needs an explicit linker root.
$(foreach arch,$(ARCHS),$(BUILD_DIR)/$(arch)/$(NAME)): $(BUILD_DIR)/%/$(NAME): swiftpm-refresh Package.swift Makefile
	@set -eu; \
		export ASCIINE_SWIFTPM_MODE=$(SAVER_BUILD_MODE); \
		set -- --scratch-path "$(@D)/swiftpm" --triple "$*-apple-macosx$(MIN_OS)" -c release; \
		$(SWIFT_BUILD) "$$@" --product AsciineEngine; \
		archive="$$($(SWIFT_BUILD) "$$@" --show-bin-path)/libAsciineEngine.a"; \
		test -s "$$archive"; \
		if [ ! -f "$@" ] || [ "$$archive" -nt "$@" ] || [ Makefile -nt "$@" ]; then \
			xcrun swiftc -target "$*-apple-macos$(MIN_OS)" -emit-library -Xlinker -bundle \
				-Xlinker -u -Xlinker '_OBJC_CLASS_$$_AsciineView' "$$archive" -o "$@.tmp"; \
			mv "$@.tmp" "$@"; \
		fi

# Switching architectures can change the bundle even when the slices are up to date.
ifneq ($(sort $(ARCHS)),$(sort $(shell lipo -archs "$(SAVER_BINARY)" 2>/dev/null)))
.PHONY: saver-archs-changed
$(SAVER): saver-archs-changed
endif

$(SAVER): $(SHADER_LIBS) $(foreach a,$(ARCHS),$(BUILD_DIR)/$(a)/$(NAME)) $(OCEAN_MESHES) $(OCEAN_MESH_DIRS) Resources/Info.plist Resources/thumbnail.png Resources/thumbnail@2x.png LICENSE Makefile
	rm -rf $@
	mkdir -p $@/Contents/MacOS $@/Contents/Resources
	lipo -create $(foreach a,$(ARCHS),$(BUILD_DIR)/$(a)/$(NAME)) -output $(SAVER_BINARY)
	mkdir -p $@/Contents/Resources/Shaders $@/Contents/Resources/OceanDrive
	cp $(SHADER_LIBS) $@/Contents/Resources/Shaders/
	@set -eu; for runtime in $(OCEAN_MESHES:$(OCEAN_RUNTIME)/%=%); do \
		destination="$@/Contents/Resources/OceanDrive/$$runtime"; \
		mkdir -p "$$(dirname "$$destination")"; \
		cp "$(OCEAN_RUNTIME)/$$runtime" "$$destination"; \
	done
	cp Resources/Info.plist $@/Contents/Info.plist
	cp LICENSE Resources/thumbnail.png Resources/thumbnail@2x.png $@/Contents/Resources/
	codesign --force --sign - $@
	@echo "built $@"

install: $(SAVER)
	mkdir -p "$(INSTALL_DIR)"
	rm -rf "$(INSTALL_DIR)/$(NAME).saver"
	cp -R $(SAVER) "$(INSTALL_DIR)/"
	@# hosts and the agent hold on to the old code until they are restarted
	-killall legacyScreenSaver WallpaperAgent 2>/dev/null; true
	@echo "installed to $(INSTALL_DIR)/$(NAME).saver"
	@echo "choose it in System Settings > Screen Saver (under Other)"

uninstall:
	rm -rf "$(INSTALL_DIR)/$(NAME).saver"

# a small host that loads the bundle like the system does
build/asciine-host: $(wildcard Tools/host/*.swift) $(ASCIINE_SRC)/Rendering/DisplayLayout.swift
	@mkdir -p build
	$(SWIFTC) -O -swift-version 5 -module-cache-path build/asciine-host-module-cache $^ -o $@

# look at it in a window
run: run-standalone

run-standalone: $(SAVER) build/asciine-host
	build/asciine-host $(SAVER)

run-screensaver: install
	Tools/asciine use "$(INSTALL_DIR)/$(NAME).saver"
	Tools/asciine start

build/OceanDrive/%.json: $(OCEAN_RUNTIME)/%.json
	@mkdir -p $(@D)
	cp $< $@

build/asciine-lifecycle-check: Makefile $(LIFECYCLE_SOURCES) Tools/lifecycle-check/main.swift | $(TOOL_SHADERS) $(TOOL_OCEAN_MESHES)
	@mkdir -p build
	$(SWIFTC) -O -swift-version 5 -module-cache-path build/lifecycle-module-cache -o $@ $(filter %.swift,$^)

check: check-selection check-host

# Keep native preferences, the shared-world registry and bundle loading in subprocesses.
check-host: $(SAVER) build/asciine-host build/asciine-lifecycle-check
	sh Tools/testing/check-packaged-host.sh "$(abspath $(SAVER))"

test-host: check-host
	sh Tools/testing/run-integration.sh AsciineHostTests "$(SWIFT_TEST_PATH)" "$(SWIFT_TEST_CONFIGURATION)"

# the off-screen renderer: `make frame` writes build/frame.png
build/asciine-render: swiftpm-refresh Package.swift Makefile | $(TOOL_SHADERS) $(TOOL_OCEAN_MESHES)
	@set -eu; \
		export ASCIINE_SWIFTPM_MODE=render; \
		set -- --scratch-path build/swift-render -c release -Xswiftc -enable-testing; \
		$(SWIFT_BUILD) "$$@" --product asciine-render; \
		executable="$$($(SWIFT_BUILD) "$$@" --show-bin-path)/asciine-render"; \
		test -x "$$executable"; \
		if [ ! -f "$@" ] || [ "$$executable" -nt "$@" ] || [ Makefile -nt "$@" ]; then \
			cp "$$executable" "$@.tmp"; \
			mv "$@.tmp" "$@"; \
		fi

export FPS_REFERENCE
.PHONY: raytrace check-raytrace check-raytrace-host check-temporal-tools
raytrace: build/asciine-render build/asciine-host build/Shaders/PathTrace.metallib build/Shaders/OceanDriveTrace.metallib

check-raytrace-host: $(SAVER) build/asciine-host build/asciine-lifecycle-check
	sh Tools/testing/check-packaged-host.sh "$(abspath $(SAVER))" --path-tracing

check-temporal-tools:
	python3 -B Tests/cli/temporal_tools.py

check-raytrace: raytrace check-temporal-tools
	build/asciine-render raytrace --check
	build/asciine-render raytrace --check-preview
	python3 Tests/cli/raytrace_capture.py

$(SHADER_DIR)/PathTrace.metallib: $(METAL_DIR)/PathTrace.air $(METAL_DIR)/TraceGrid.air

$(METAL_DIR)/PathTrace.air: $(GRID_DIR)/PathTrace.metal $(GRID_DIR)/Grid.h
$(METAL_DIR)/TraceGrid.air: $(GRID_DIR)/Grid.metal $(GRID_DIR)/Grid.h
$(METAL_DIR)/PathTrace.air $(METAL_DIR)/TraceGrid.air: Makefile
	@mkdir -p $(@D)
	$(METAL_XCRUN) -sdk macosx metal -target air64-apple-macos14.0 -std=metal3.1 -fmodules-cache-path=$(METAL_DIR)/module-cache -I$(GRID_DIR) -fmetal-math-mode=safe -c $(filter %.metal,$^) -o $@

$(SHADER_DIR)/OceanDriveTrace.metallib: $(METAL_DIR)/OceanDriveTrace.air

$(METAL_DIR)/OceanDriveTrace.air: $(ASCIINE_SRC)/OceanDrive/Rendering/TraceShaders/OceanDriveTrace.metal $(GRID_DIR)/Grid.h $(wildcard $(ASCIINE_SRC)/OceanDrive/Rendering/Shaders/*.h) Makefile
	@mkdir -p $(@D)
	$(METAL_XCRUN) -sdk macosx metal -target air64-apple-macos14.0 -std=metal3.1 -fmodules-cache-path=$(METAL_DIR)/module-cache -I$(GRID_DIR) -I$(call scene_shader_dir,OceanDrive) -fmetal-math-mode=safe -fmetal-math-fp32-functions=fast -c $(filter %.metal,$^) -o $@

check-fps: build/asciine-host build/energy/asciine-benchmark
fps-snapshot check-fps:
	@set -eu; \
		if [ "$@" = check-fps ] && ! test -f "$$FPS_REFERENCE/Contents/MacOS/Asciine"; then \
			echo "Set FPS_REFERENCE to the .saver bundle printed by make fps-snapshot" >&2; exit 1; \
		fi; \
		mkdir -p build; run=$$(mktemp -d build/fps.XXXXXX); \
		$(MAKE) saver BUILD_DIR="$$run" ARCHS="$$(uname -m)" SAVER_BUILD_MODE=energy; \
		if [ "$@" = fps-snapshot ]; then echo "$$PWD/$$run/$(NAME).saver"; \
		else build/energy/asciine-benchmark fps-compare "$$FPS_REFERENCE" "$$run/$(NAME).saver" "$$run/results"; fi

check-reef: build/asciine-render
	build/asciine-render --scene aquarium --compare

check-ocean-drive: build/asciine-render
	build/asciine-render --scene ocean-drive --compare
	python3 Tests/cli/ocean_capture.py

.PHONY: export-ocean-assets check-ocean-assets check-ocean-blender
export-ocean-assets: build/asciine-render
	$(BLENDER_ASSETS) ocean-drive $(if $(ASSET),"$(ASSET)")

check-ocean-assets: build/asciine-render
	$(BLENDER_ASSETS) ocean-drive --check
	python3 -B Tests/cli/ocean_asset.py
	$(OCEAN_BLENDER_FIXTURES)

check-ocean-blender: build/asciine-render
	$(OCEAN_BLENDER_FIXTURES)

check-snapshot-inspect: build/asciine-render
	python3 Tests/cli/snapshot_inspect.py

check-spheres: build/asciine-render
	build/asciine-render --scene spheres --compare
	$(MAKE) check-visual VISUAL_SCENE=spheres VISUAL_REFERENCE=Tests/visual/spheres

VISUAL_SCENE ?= aquarium
VISUAL_REFERENCE ?= Tests/visual/reference

check-visual: build/asciine-render
	@set -e; run=$$(mktemp -d build/visual.XXXXXX); \
		build/asciine-render snapshot capture "$$run/candidate" "$$(git describe --always --dirty)" --scene "$(VISUAL_SCENE)"; \
		build/asciine-render snapshot compare "$(VISUAL_REFERENCE)" "$$run/candidate" "$$run/report"

frame: build/asciine-render
	build/asciine-render --size 1512x982 --scale 2 --times 14.5 --out build/frame.png

thumbnail: build/asciine-render
	build/asciine-render --size 720x450 --scale 1 --times 14.5 --no-hud --out build/thumb.png
	sips -z 180 288 build/thumb.png --out Resources/thumbnail.png >/dev/null
	sips -z 360 576 build/thumb.png --out Resources/thumbnail@2x.png >/dev/null

build/music/asciine-music: Archive/music/main.swift
	@mkdir -p $(@D)
	$(SWIFTC) -O -wmo -swift-version 5 -module-cache-path build/asciine-music-module-cache $< -o $@

build/music/ambient.wav: build/music/asciine-music
	$< $@

# Offline preview clips with synthesized audio, 16:9 and 9:16 (needs ffmpeg).
promo: build/asciine-render build/music/ambient.wav
	@mkdir -p promo
	ffmpeg -v error -y -ss 26 -t 34 -i build/music/ambient.wav \
		-af "afade=t=in:d=1.5,afade=t=out:st=31:d=3,volume=4dB" build/bed.wav
	for spec in horizontal:1920x1080 vertical:1080x1920; do \
		build/asciine-render --size $${spec#*:} --scale 1 --video 1.5,34,30 2>/dev/null | \
		ffmpeg -v error -y -f rawvideo -pix_fmt bgra -s $${spec#*:} -r 30 -i - -i build/bed.wav \
			-c:v libx264 -preset slow -crf 17 -pix_fmt yuv420p -vf "fade=t=out:st=33:d=1" \
			-c:a aac -b:a 192k -shortest -movflags +faststart promo/asciine-$${spec%%:*}.mp4; \
	done

zip: $(SAVER)
	cd build && rm -f $(NAME).saver.zip && ditto -c -k --keepParent $(NAME).saver $(NAME).saver.zip

DMG := build/$(NAME).dmg

build/dmg-background: Tools/dmg/main.swift
	@mkdir -p build
	$(SWIFTC) -O -swift-version 5 Tools/dmg/main.swift -o $@

build/dmg-bg.tiff: build/asciine-render build/dmg-background
	build/asciine-render --size 660x420 --scale 2 --times 14.5 --no-hud --out build/dmg-frame.png
	build/dmg-background build/dmg-frame.png build/dmg-bg.png 1
	build/dmg-background build/dmg-frame.png build/dmg-bg@2x.png 2
	tiffutil -cathidpicheck build/dmg-bg.png build/dmg-bg@2x.png -out $@

dmg: $(SAVER) build/dmg-bg.tiff
	rm -rf build/dmg $(DMG) build/rw.dmg
	mkdir -p build/dmg/.background
	cp -R $(SAVER) build/dmg/
	ln -s "/Library/Screen Savers" "build/dmg/Screen Savers"
	cp build/dmg-bg.tiff build/dmg/.background/background.tiff
	hdiutil create -quiet -srcfolder build/dmg -volname "$(NAME)" -fs HFS+ -format UDRW build/rw.dmg
	hdiutil attach -quiet -nobrowse -noautoopen -mountpoint build/mnt build/rw.dmg
	osascript Tools/dmg/layout.applescript "$(CURDIR)/build/mnt" "$(NAME).saver"
	sync; hdiutil detach -quiet build/mnt
	hdiutil convert -quiet build/rw.dmg -format UDZO -imagekey zlib-level=9 -o $(DMG)
	rm -f build/rw.dmg
	@echo "built $(DMG)"

clean:
	rm -rf build
