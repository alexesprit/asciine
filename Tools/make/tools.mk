# Standalone developer tools built via SwiftPM (plus ocean runtime asset staging).

TOOLS_SCRATCH := $(TOOLS_DIR)/swift-tools
TOOLS_MAKEFILES := Makefile Package.swift Tools/make/tools.mk
OCEAN_RSYNC_FILTERS := --include='*/' --include='*.json' --exclude='*' --prune-empty-dirs

# Stage only *.json runtime assets beside standalone tools, repairing missing/corrupted files and removing stale ones.
.PHONY: stage-ocean-assets
stage-ocean-assets:
	@set -eu; \
		mkdir -p "$(TOOLS_DIR)/OceanDrive"; \
		rsync -a --delete --checksum $(OCEAN_RSYNC_FILTERS) "$(OCEAN_RUNTIME)/" "$(TOOLS_DIR)/OceanDrive/"

# Hold a kernel lock across the SwiftPM calls and publication of the executable.
define swiftpm_tool
@set -eu; \
	export ASCIINE_SWIFTPM_MODE=tools; \
	mkdir -p "$(@D)" "$(TOOLS_SCRATCH)/module-cache"; \
	exec 9>>"$(TOOLS_SCRATCH)/tools.lock"; \
	/usr/bin/lockf 9; \
	set -- --scratch-path "$(TOOLS_SCRATCH)" -c release -Xswiftc -module-cache-path -Xswiftc "$(CURDIR)/$(TOOLS_SCRATCH)/module-cache" $(2); \
	$(SWIFT_BUILD) "$$@" --product $(1); \
	executable="$$($(SWIFT_BUILD) "$$@" --show-bin-path)/$(1)"; \
	test -x "$$executable"; \
	if [ ! -f "$@" ] || [ "$$executable" -nt "$@" ] || [ Makefile -nt "$@" ] || [ Tools/make/tools.mk -nt "$@" ]; then \
		cp "$$executable" "$@.tmp.$$$$"; \
		mv "$@.tmp.$$$$" "$@"; \
	fi
endef

.PHONY: swiftpm-refresh
swiftpm-refresh:

$(TOOLS_DIR)/asciine-render: swiftpm-refresh $(TOOLS_MAKEFILES) | $(TOOL_SHADERS) stage-ocean-assets
	$(call swiftpm_tool,asciine-render,-Xswiftc -enable-testing)

$(TOOLS_DIR)/asciine-config: swiftpm-refresh $(TOOLS_MAKEFILES)
	$(call swiftpm_tool,asciine-config,-Xswiftc -enable-testing)

$(TOOLS_DIR)/asciine-lifecycle-check: swiftpm-refresh $(TOOLS_MAKEFILES) | $(TOOL_SHADERS) stage-ocean-assets
	$(call swiftpm_tool,asciine-lifecycle-check,-Xswiftc -enable-testing)

$(TOOLS_DIR)/dmg-background: swiftpm-refresh $(TOOLS_MAKEFILES)
	$(call swiftpm_tool,dmg-background,-Xswiftc -enable-testing)
