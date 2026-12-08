# Optional Blender asset authoring, export, and compatibility checks.

BLENDER ?= /Applications/Blender.app/Contents/MacOS/Blender
BLENDER_ASSETS = BLENDER="$(BLENDER)" python3 -B -m Tools.blender.cli
OCEAN_BLENDER_FIXTURES = python3 -B Tests/cli/ocean_blender.py "$(BLENDER)"

.PHONY: export-ocean-assets check-ocean-assets check-ocean-blender

export-ocean-assets: $(TOOLS_DIR)/asciine-render
	$(BLENDER_ASSETS) ocean-drive $(if $(ASSET),"$(ASSET)")

check-ocean-assets: $(TOOLS_DIR)/asciine-render
	$(BLENDER_ASSETS) ocean-drive --check
	sh Tools/testing/run-integration.sh AsciineCLITests.OceanAssetCLITests "$(SWIFT_TEST_PATH)" "$(SWIFT_TEST_CONFIGURATION)" "$(abspath $(TOOLS_DIR)/asciine-render)"
	$(OCEAN_BLENDER_FIXTURES)

check-ocean-blender: $(TOOLS_DIR)/asciine-render
	$(OCEAN_BLENDER_FIXTURES)
