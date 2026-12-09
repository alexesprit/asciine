# Native .saver bundle compilation, universal packaging, signing, installation, and local host.

SAVER := $(SAVER_DIR)/$(NAME).saver
SAVER_BINARY := $(SAVER)/Contents/MacOS/$(NAME)
SAVER_MAKEFILES := Makefile Package.swift Tools/make/saver.mk

# The bundle loader resolves AsciineView by name, so the archive needs an explicit linker root.
$(foreach arch,$(ARCHS),$(SAVER_DIR)/$(arch)/$(NAME)): $(SAVER_DIR)/%/$(NAME): swiftpm-refresh $(SAVER_MAKEFILES)
	@set -eu; \
		export ASCIINE_SWIFTPM_MODE=$(SAVER_BUILD_MODE); \
		set -- --scratch-path "$(@D)/swiftpm" --triple "$*-apple-macosx$(MIN_OS)" -c release; \
		$(SWIFT_BUILD) "$$@" --product AsciineEngine; \
		archive="$$($(SWIFT_BUILD) "$$@" --show-bin-path)/libAsciineEngine.a"; \
		test -s "$$archive"; \
		if [ ! -f "$@" ] || [ "$$archive" -nt "$@" ] || [ Makefile -nt "$@" ] || [ Tools/make/saver.mk -nt "$@" ]; then \
			xcrun swiftc -target "$*-apple-macos$(MIN_OS)" -emit-library -Xlinker -bundle \
				-Xlinker -u -Xlinker '_OBJC_CLASS_$$_AsciineView' "$$archive" -o "$@.tmp.$$$$"; \
			mv "$@.tmp.$$$$" "$@"; \
		fi

# Switching architectures or missing/extra packaged assets require rebuilding and re-signing the bundle.
ifneq ($(sort $(ARCHS)),$(sort $(shell lipo -archs "$(SAVER_BINARY)" 2>/dev/null)))
.PHONY: saver-archs-changed
$(SAVER): saver-archs-changed
endif

EXPECTED_OCEAN_REL := $(patsubst $(OCEAN_RUNTIME)/%,%,$(OCEAN_MESHES))
PACKAGED_OCEAN_REL := $(shell find "$(SAVER)/Contents/Resources/OceanDrive" -type f -name '*.json' 2>/dev/null | sed 's|^$(SAVER)/Contents/Resources/OceanDrive/||' | sort)
ifneq ($(EXPECTED_OCEAN_REL),$(PACKAGED_OCEAN_REL))
.PHONY: saver-assets-changed
$(SAVER): saver-assets-changed
endif

$(SAVER): $(SHADER_LIBS) $(foreach a,$(ARCHS),$(SAVER_DIR)/$(a)/$(NAME)) $(OCEAN_MESHES) $(OCEAN_MESH_DIRS) Resources/Info.plist Resources/thumbnail.png Resources/thumbnail@2x.png LICENSE $(SAVER_MAKEFILES)
	rm -rf $@
	mkdir -p $@/Contents/MacOS $@/Contents/Resources/Shaders $@/Contents/Resources/OceanDrive
	lipo -create $(foreach a,$(ARCHS),$(SAVER_DIR)/$(a)/$(NAME)) -output $(SAVER_BINARY)
	cp $(SHADER_LIBS) $@/Contents/Resources/Shaders/
	rsync -a $(OCEAN_RSYNC_FILTERS) "$(OCEAN_RUNTIME)/" "$@/Contents/Resources/OceanDrive/"
	cp Resources/Info.plist $@/Contents/Info.plist
	cp LICENSE Resources/thumbnail.png Resources/thumbnail@2x.png $@/Contents/Resources/
	codesign --force --sign - $@
	@echo "built $@"

# Dynamic bundle host: intentionally does not link AsciineEngine so loading Asciine.saver
# never triggers duplicate Objective-C class definitions for AsciineView.
HOST_SHARED_SOURCES := $(ASCIINE_SRC)/Rendering/DisplayLayout.swift $(ASCIINE_SRC)/World/SceneClock.swift \
    $(ASCIINE_SRC)/OceanDrive/Diagnostics/OceanDriveWeatherSpeed.swift

$(TOOLS_DIR)/asciine-host: $(wildcard Tools/host/*.swift) $(HOST_SHARED_SOURCES) Makefile Tools/make/saver.mk
	@set -eu; \
		mkdir -p $(@D); \
		tmp="$@.tmp.$$$$"; \
		trap 'rm -f "$$tmp"' EXIT; \
		$(SWIFTC) -O -swift-version 5 -module-cache-path $(TOOLS_DIR)/asciine-host-module-cache $(filter %.swift,$^) -o "$$tmp"; \
		mv "$$tmp" "$@"

.PHONY: saver install uninstall run run-standalone run-screensaver

saver: $(SAVER)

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

run: run-standalone

run-standalone: $(SAVER) $(TOOLS_DIR)/asciine-host
	$(TOOLS_DIR)/asciine-host $(SAVER)

run-screensaver: install
	Tools/asciine use "$(INSTALL_DIR)/$(NAME).saver"
	Tools/asciine start
