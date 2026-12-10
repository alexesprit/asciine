# Code quality: SwiftLint, swift-format, Ruff, rumdl, Pyright, Periphery, and Lefthook.

SWIFT_PATHS := Sources Tools Package.swift $(wildcard Tests/*Tests)
PYTHON_PATHS := Tools/blender Tools/performance Tests/cli
UV ?= uv
PYTHON_RUN := $(UV) run --frozen --group dev
SWIFTFORMAT := xcrun swift-format
SWIFTLINT = swiftc=$$(xcrun --find swiftc) && TOOLCHAIN_DIR="$${swiftc%/usr/bin/swiftc}" swiftlint

.PHONY: lint lint\:fix format format\:fix typecheck unused hooks

lint:
	$(SWIFTLINT) lint --strict --quiet --no-cache $(SWIFT_PATHS)
	$(PYTHON_RUN) ruff check $(PYTHON_PATHS)
	$(PYTHON_RUN) rumdl check .

lint\:fix:
	$(SWIFTLINT) lint --fix --no-cache $(SWIFT_PATHS)
	$(PYTHON_RUN) ruff check --fix $(PYTHON_PATHS)
	$(PYTHON_RUN) rumdl check --fix .
	$(MAKE) lint

format:
	$(SWIFTFORMAT) lint --strict --recursive $(SWIFT_PATHS)
	$(PYTHON_RUN) ruff format --check $(PYTHON_PATHS)
	$(PYTHON_RUN) rumdl fmt --check .

format\:fix:
	$(SWIFTFORMAT) format --in-place --recursive $(SWIFT_PATHS)
	$(PYTHON_RUN) ruff format $(PYTHON_PATHS)
	$(PYTHON_RUN) rumdl fmt .

typecheck:
	$(PYTHON_RUN) pyright

hooks:
	lefthook install

# Index all SwiftPM tools (with energy instrumentation enabled) plus the dynamic bundle host.
unused:
	@mkdir -p $(TOOLS_DIR)
	@set -e; scan=$$(mktemp -d $(TOOLS_DIR)/periphery.XXXXXX); \
		trap 'rm -rf "$$scan"' EXIT; \
		for product in asciine-render asciine-config asciine-lifecycle-check dmg-background; do \
			ASCIINE_SWIFTPM_MODE=tools $(SWIFT_BUILD) --disable-index-store --scratch-path "$$scan/swiftpm-tools" \
				--product "$$product" -Xswiftc -enable-testing -Xswiftc -DASCIINE_ENERGY_BENCHMARK \
				-Xswiftc -index-store-path -Xswiftc "$$PWD/$$scan/index" -Xswiftc -index-ignore-system-modules; \
		done; \
		ASCIINE_SWIFTPM_MODE=energy $(SWIFT_BUILD) --disable-index-store --scratch-path "$$scan/swiftpm-energy" \
			--product asciine-benchmark \
			-Xswiftc -index-store-path -Xswiftc "$$PWD/$$scan/index" -Xswiftc -index-ignore-system-modules; \
		$(SWIFTC) -swift-version 5 -module-cache-path $(TOOLS_DIR)/periphery-module-cache \
			-index-store-path "$$scan/index" -index-ignore-system-modules \
			-module-name AsciineHost -o "$$scan/host" $(wildcard Tools/host/*.swift) $(HOST_SHARED_SOURCES); \
		printf '{"indexstores":["%s/index"],"plists":["Resources/Info.plist"],"test_targets":[],"xibs":[],"xcdatamodels":[],"xcmappingmodels":[]}\n' \
			"$$scan" > "$$scan/project.json"; \
		periphery scan --generic-project-config "$$scan/project.json" --retain-objc-annotated \
			--retain-encodable-properties --retain-equatable-properties --disable-update-check --strict
