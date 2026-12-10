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

# Hold a kernel lock across SwiftPM, receipt generation and executable publication.
# Only a rebuilt render executable gets a new receipt; cached copies retain theirs.
# UUID-matched debug information identifies actual Swift producers, including mixed builds.
define swiftpm_tool
@set -eu; \
	export ASCIINE_SWIFTPM_MODE=tools; \
	mkdir -p "$(@D)" "$(TOOLS_SCRATCH)/module-cache"; \
	exec 9>>"$(TOOLS_SCRATCH)/tools.lock"; \
	/usr/bin/lockf 9; \
	set -- --scratch-path "$(TOOLS_SCRATCH)" -c release -Xswiftc -module-cache-path -Xswiftc "$(CURDIR)/$(TOOLS_SCRATCH)/module-cache" $(2); \
	started=$$(mktemp "$(TOOLS_SCRATCH)/build-start.XXXXXX"); \
	trap 'rm -f "$$started"' EXIT; \
	$(SWIFT_BUILD) "$$@" --product $(1); \
	executable="$$($(SWIFT_BUILD) "$$@" --show-bin-path)/$(1)"; \
	test -x "$$executable"; \
	if [ "$(1)" = asciine-render ]; then \
		if [ "$$executable" -nt "$$started" ]; then \
			{ shasum -a 256 "$$executable"; \
				printf '%s\n' 'SwiftPM executable build'; \
				printf '%s\n' 'Xcode selected at build invocation:'; \
				xcodebuild -version 2>&1 || printf '%s\n' 'Unknown Xcode version'; \
				binary_uuid=$$(xcrun dwarfdump --uuid "$$executable" 2>/dev/null | awk '{print $$2}' | sort); \
				dsym_uuid=$$(xcrun dwarfdump --uuid "$$executable.dSYM" 2>/dev/null | awk '{print $$2}' | sort); \
				printf '%s\n' 'Swift compile-unit producers (UUID-matched dSYM):'; \
				if [ -n "$$binary_uuid" ] && [ "$$binary_uuid" = "$$dsym_uuid" ]; then \
					producers=$$(xcrun dwarfdump --debug-info --recurse-depth=0 "$$executable.dSYM" 2>/dev/null \
						| sed -n '/DW_AT_producer.*Swift/s/.*("\(.*\)").*/\1/p' | sort -u); \
					printf '%s\n' "$${producers:-Unknown Swift compiler (no producer information)}"; \
				else \
					printf '%s\n' 'Unknown Swift compiler (missing or mismatched dSYM)'; \
				fi; \
			} > "$$executable.build.txt.tmp"; \
			mv "$$executable.build.txt.tmp" "$$executable.build.txt"; \
		fi; \
		if [ -f "$$executable.build.txt" ]; then \
			cp "$$executable.build.txt" "$@.build.txt.tmp"; \
			mv "$@.build.txt.tmp" "$@.build.txt"; \
		else \
			rm -f "$@.build.txt"; \
		fi; \
	fi; \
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
