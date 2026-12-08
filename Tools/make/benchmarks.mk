# Instrumented energy benchmark builds and Unlimited FPS comparisons.

export FPS_REFERENCE FPS_CANDIDATE FPS_WARMUP FPS_DURATION FPS_REPETITIONS

.PHONY: benchmark-saver benchmark-tool fps-snapshot check-fps

benchmark-saver:
	$(MAKE) -B saver SAVER_DIR=$(ENERGY_DIR) SAVER_BUILD_MODE=energy
	@{ set -e; shasum -a 256 $(ENERGY_DIR)/Asciine.saver/Contents/MacOS/Asciine; \
	   git rev-parse HEAD; \
	   printf '%s\n' 'Working tree status (empty means clean)'; \
	   git status --porcelain; \
	   printf '%s\n' 'Build: ASCIINE_SWIFTPM_MODE=energy $(SWIFT_BUILD) -c release --product AsciineEngine' \
	       'Swift define: ASCIINE_ENERGY_BENCHMARK' \
	       'Architectures: $(ARCHS)' 'Minimum macOS: $(MIN_OS)'; \
	   $(SWIFTC) --version; } > $(ENERGY_DIR)/Asciine.saver.build.txt

$(ENERGY_DIR)/asciine-benchmark: swiftpm-refresh Makefile Package.swift Tools/make/benchmarks.mk
	@set -eu; \
		export ASCIINE_SWIFTPM_MODE=energy; \
		mkdir -p "$(@D)"; \
		set -- --scratch-path "$(ENERGY_DIR)/swiftpm-tool" -c release; \
		$(SWIFT_BUILD) "$$@" --product asciine-benchmark; \
		executable="$$($(SWIFT_BUILD) "$$@" --show-bin-path)/asciine-benchmark"; \
		test -x "$$executable"; \
		if [ ! -f "$@" ] || [ "$$executable" -nt "$@" ] || [ Makefile -nt "$@" ] || [ Tools/make/benchmarks.mk -nt "$@" ]; then \
			cp "$$executable" "$@.tmp.$$$$"; \
			mv "$@.tmp.$$$$" "$@"; \
		fi

benchmark-tool: $(ENERGY_DIR)/asciine-benchmark

check-fps: $(TOOLS_DIR)/asciine-host $(ENERGY_DIR)/asciine-benchmark
fps-snapshot check-fps:
	@set -eu; \
		if [ "$@" = check-fps ] && ! test -f "$$FPS_REFERENCE/Contents/MacOS/Asciine"; then \
			echo "Set FPS_REFERENCE to a before .saver bundle" >&2; exit 1; \
		fi; \
		mkdir -p $(TOOLS_DIR); run=$$(mktemp -d $(TOOLS_DIR)/fps.XXXXXX); \
		if [ "$@" = fps-snapshot ]; then \
			$(MAKE) saver SAVER_DIR="$$run" ARCHS="$$(uname -m)" SAVER_BUILD_MODE=energy; \
			echo "$$PWD/$$run/$(NAME).saver"; \
		else \
			after="$${FPS_CANDIDATE:-}"; \
			if [ -z "$$after" ]; then \
				$(MAKE) saver SAVER_DIR="$$run" ARCHS="$$(uname -m)" SAVER_BUILD_MODE=energy; \
				after="$$run/$(NAME).saver"; \
			elif ! test -f "$$after/Contents/MacOS/Asciine"; then \
				echo "FPS_CANDIDATE must point to an .saver bundle" >&2; exit 1; \
			fi; \
			$(ENERGY_DIR)/asciine-benchmark fps-compare "$$FPS_REFERENCE" "$$after" "$$run/results" \
				--warmup "$${FPS_WARMUP:-5}" --duration "$${FPS_DURATION:-12}" --repetitions "$${FPS_REPETITIONS:-4}"; \
		fi
