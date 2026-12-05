NAME      := Asciine
BUILD_DIR ?= build
SAVER     := $(BUILD_DIR)/$(NAME).saver
MIN_OS    := 13.0
ARCHS     := arm64 x86_64
SWIFTC    := xcrun swiftc
SWIFTFLAGS := -O -wmo -swift-version 5 -parse-as-library -module-name $(NAME)

ASCIINE_SRC  := Sources/Asciine
SCENE_SOURCES := $(shell find $(addprefix $(ASCIINE_SRC)/,Reef Spheres OceanDrive) -name '*.swift' | sort)
CORE      := $(SCENE_SOURCES) $(wildcard $(ASCIINE_SRC)/Rendering/*.swift $(ASCIINE_SRC)/ASCII/*.swift)
SOURCES   := $(CORE) $(wildcard $(ASCIINE_SRC)/Host/*.swift)
RENDER_SOURCES := $(CORE) $(wildcard Tools/render/*.swift)
CLI_SOURCES := $(wildcard Tools/cli/*.swift) $(ASCIINE_SRC)/Host/FrameLimit.swift $(ASCIINE_SRC)/Rendering/RenderBackend.swift
CONFIG_SOURCES := $(CLI_SOURCES) $(ASCIINE_SRC)/OceanDrive/World/OceanDriveClock.swift Tools/config/main.swift
BENCHMARK_SOURCES := $(CLI_SOURCES) $(wildcard Tools/benchmark/*.swift) $(ASCIINE_SRC)/Host/BenchmarkReef.swift
BENCHMARK_TEST := Tools/benchmark-tests/Checks.swift
SWIFT_PATHS := Sources Tools
SWIFTFORMAT := xcrun swift-format
SWIFTLINT = swiftc=$$(xcrun --find swiftc) && TOOLCHAIN_DIR="$${swiftc%/usr/bin/swiftc}" swiftlint
INSTALL_DIR := $(HOME)/Library/Screen Savers

.PHONY: all saver install uninstall run check thumbnail frame promo zip dmg clean benchmark-saver benchmark-tool check-benchmark check-visual
.PHONY: check-reef check-traffic fps-snapshot check-fps check-spheres check-ocean-drive check-snapshot-inspect
.PHONY: ci lint lint\:fix format format\:fix unused hooks

all: saver

ci: lint format unused check check-reef check-weather check-traffic check-benchmark check-visual check-spheres check-ocean-drive check-snapshot-inspect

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

# Periphery's generic project mode consumes indexes from the existing swiftc modules.
unused:
	@mkdir -p build
	@set -e; scan=$$(mktemp -d build/periphery.XXXXXX); \
		trap 'rm -rf "$$scan"' EXIT; \
		index() { $(SWIFTC) -swift-version 5 -module-cache-path build/periphery-module-cache \
			-index-store-path "$$scan/index" -index-ignore-system-modules "$$@"; }; \
		index -emit-library -parse-as-library -module-name $(NAME) -o "$$scan/saver-release.dylib" $(SOURCES); \
		index -emit-library -parse-as-library -module-name $(NAME) -D ASCIINE_ENERGY_BENCHMARK -o "$$scan/saver.dylib" $(SOURCES); \
		index -module-name AsciineRender -o "$$scan/render" $(RENDER_SOURCES); \
		index -module-name AsciineConfig -o "$$scan/config" $(CONFIG_SOURCES); \
		index -module-name AsciineBenchmark -D ASCIINE_ENERGY_BENCHMARK -o "$$scan/benchmark" $(BENCHMARK_SOURCES); \
		index -module-name AsciineBenchmark -D ASCIINE_ENERGY_BENCHMARK -D BENCHMARK_TESTS \
			-o "$$scan/benchmark-check" $(BENCHMARK_SOURCES) $(BENCHMARK_TEST); \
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
SHADER_LIBS := $(SHADER_DIR)/ASCII.metallib $(SCENE_LIBS) $(SCENE_LIBS:.metallib=-legacy.metallib)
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

saver: $(SAVER)

benchmark-saver:
	$(MAKE) -B saver BUILD_DIR=build/energy SWIFTFLAGS="$(SWIFTFLAGS) -module-cache-path build/energy/module-cache -D ASCIINE_ENERGY_BENCHMARK"

	@{ set -e; shasum -a 256 build/energy/Asciine.saver/Contents/MacOS/Asciine; \
	   git rev-parse HEAD; \
	   printf '%s\n' 'Working tree status (empty means clean)'; \
	   git status --porcelain; \
	   printf '%s\n' 'Build flags: $(SWIFTFLAGS) -module-cache-path build/energy/module-cache -D ASCIINE_ENERGY_BENCHMARK' \
	       'Architectures: $(ARCHS)' 'Minimum macOS: $(MIN_OS)'; \
	   $(SWIFTC) --version; } > build/energy/Asciine.saver.build.txt

benchmark-tool: build/energy/asciine-benchmark

build/asciine-config: Makefile $(CONFIG_SOURCES)
	@mkdir -p $(@D)
	$(SWIFTC) -O -swift-version 5 -module-cache-path $(@D)/asciine-config-module-cache -o $@ $(filter %.swift,$^)

build/energy/asciine-benchmark: Makefile $(BENCHMARK_SOURCES)
	@mkdir -p $(@D)
	$(SWIFTC) -O -swift-version 5 -D ASCIINE_ENERGY_BENCHMARK -module-cache-path $(@D)/module-cache -o $@ $(filter %.swift,$^)

check-benchmark: build/energy/asciine-benchmark-check build/asciine-config
	build/energy/asciine-benchmark-check

build/energy/asciine-benchmark-check: Makefile $(BENCHMARK_SOURCES) $(BENCHMARK_TEST)
	@mkdir -p $(@D)
	$(SWIFTC) -O -swift-version 5 -D ASCIINE_ENERGY_BENCHMARK -D BENCHMARK_TESTS -module-cache-path $(@D)/module-cache -o $@ $(filter %.swift,$^)

$(BUILD_DIR)/%/$(NAME): $(SOURCES)
	@mkdir -p $(dir $@)
	$(SWIFTC) $(SWIFTFLAGS) -target $*-apple-macos$(MIN_OS) \
		-emit-library -Xlinker -bundle -o $@ $(SOURCES)

$(SAVER): $(SHADER_LIBS) $(foreach a,$(ARCHS),$(BUILD_DIR)/$(a)/$(NAME)) Resources/Info.plist Resources/thumbnail.png Resources/thumbnail@2x.png LICENSE Makefile
	rm -rf $@
	mkdir -p $@/Contents/MacOS $@/Contents/Resources
	lipo -create $(foreach a,$(ARCHS),$(BUILD_DIR)/$(a)/$(NAME)) -output $@/Contents/MacOS/$(NAME)
	mkdir -p $@/Contents/Resources/Shaders
	cp $(SHADER_LIBS) $@/Contents/Resources/Shaders/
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
run: $(SAVER) build/asciine-host
	build/asciine-host $(SAVER)

build/asciine-lifecycle-check: Makefile $(SOURCES) Tools/lifecycle-check/main.swift Tools/lifecycle-check/ShaderConstants.h $(GRID_DIR)/CameraConstants.h $(ASCIINE_SRC)/OceanDrive/Rendering/Shaders/OceanDriveConstants.h | $(TOOL_SHADERS)
	@mkdir -p build
	$(SWIFTC) -O -swift-version 5 -import-objc-header Tools/lifecycle-check/ShaderConstants.h -module-cache-path build/lifecycle-module-cache -o $@ $(filter %.swift,$^)

# Exercise scene lifetime, then smoke-test the packaged saver in both host sizes.
check: $(SAVER) build/asciine-host build/asciine-lifecycle-check
	python3 Tests/cli/selection.py
	@home=$$(mktemp -d build/lifecycle.XXXXXX); CFFIXED_USER_HOME="$$PWD/$$home" build/asciine-lifecycle-check
	build/asciine-host $(SAVER) --preview --frames 30
	build/asciine-host $(SAVER) --frames 30
	build/asciine-host $(SAVER) --layout Tests/layouts/laptop.json --frames 8

# the off-screen renderer: `make frame` writes build/frame.png
build/asciine-render: Makefile $(RENDER_SOURCES) | $(TOOL_SHADERS)
	@mkdir -p build
	$(SWIFTC) -O -wmo -swift-version 5 -module-name AsciineRender -module-cache-path build/asciine-render-module-cache $(RENDER_SOURCES) -o $@

export FPS_REFERENCE
check-fps: build/asciine-host build/energy/asciine-benchmark
fps-snapshot check-fps:
	@set -eu; \
		if [ "$@" = check-fps ] && ! test -f "$$FPS_REFERENCE/Contents/MacOS/Asciine"; then \
			echo "Set FPS_REFERENCE to the .saver bundle printed by make fps-snapshot" >&2; exit 1; \
		fi; \
		mkdir -p build; run=$$(mktemp -d build/fps.XXXXXX); \
		$(MAKE) saver BUILD_DIR="$$run" ARCHS="$$(uname -m)" \
			SWIFTFLAGS="$(SWIFTFLAGS) -module-cache-path build/fps-module-cache -D ASCIINE_ENERGY_BENCHMARK"; \
		if [ "$@" = fps-snapshot ]; then echo "$$PWD/$$run/$(NAME).saver"; \
		else build/energy/asciine-benchmark fps-compare "$$FPS_REFERENCE" "$$run/$(NAME).saver" "$$run/results"; fi

.PHONY: check-weather
check-weather: build/weather-check
	build/weather-check

build/weather-check: $(ASCIINE_SRC)/Rendering/Core.swift $(ASCIINE_SRC)/OceanDrive/World/OceanDriveWeather.swift $(ASCIINE_SRC)/OceanDrive/Rendering/RainGeneration.swift Tools/weather-tests/main.swift
	@mkdir -p build
	$(SWIFTC) -O -wmo -swift-version 5 -module-cache-path build/weather-module-cache $^ -o $@

TRAFFIC_CHECK := $(ASCIINE_SRC)/Rendering/Core.swift $(ASCIINE_SRC)/OceanDrive/World/StreetCar.swift $(ASCIINE_SRC)/OceanDrive/World/TrafficSettings.swift $(ASCIINE_SRC)/OceanDrive/World/OceanDriveTraffic.swift Tools/traffic-tests/main.swift
build/traffic-check: $(TRAFFIC_CHECK)
	@mkdir -p build
	$(SWIFTC) -O -wmo -swift-version 5 -module-cache-path build/traffic-module-cache $(TRAFFIC_CHECK) -o $@

check-traffic: build/traffic-check
	build/traffic-check

check-reef: build/asciine-render
	build/asciine-render --scene aquarium --compare

check-ocean-drive: build/asciine-render
	build/asciine-render --scene ocean-drive --compare
	python3 Tests/cli/ocean_capture.py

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
