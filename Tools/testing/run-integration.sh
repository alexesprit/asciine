#!/bin/sh
set -eu

suite=$1
scratch=$2
configuration=$3
shaders=${4:-}
report=$(mktemp -d "${TMPDIR:-/tmp}/asciine-testing.XXXXXX")
staged=
cleanup() {
    if [ -n "$staged" ]; then rm "$staged"; fi
    rm -r "$report"
}
trap cleanup EXIT

run_tests() {
    xcrun swift test --scratch-path "$scratch" -c "$configuration" "$@"
}

case "$suite" in
    *.*)
        prefix="$suite/"
        filter="^$(printf '%s' "$suite" | sed 's/\./\\./g')/"
        ;;
    *)
        prefix="$suite."
        filter="^$suite\\."
        ;;
esac

if ! run_tests list >"$report/discovered" 2>&1; then
    cat "$report/discovered"
    exit 1
fi
selected=$(awk -v prefix="$prefix" 'index($0, prefix) == 1 { count++ } END { print count+0 }' "$report/discovered")
if [ "$selected" -eq 0 ]; then
    printf 'No required tests discovered for %s\n' "$suite" >&2
    exit 1
fi

case "$suite" in
    AsciineMetalTests|AsciineHostTests)
        case "$shaders" in /*) ;; *) printf 'Expected an absolute shader directory\n' >&2; exit 1 ;; esac
        bin=$(xcrun swift build --scratch-path "$scratch" -c "$configuration" --show-bin-path)
        runner="$bin/$suite.xctest/Contents/MacOS"
        test -x "$runner/$suite" || { printf 'Missing SwiftPM test executable in %s\n' "$runner" >&2; exit 1; }
        destination="$runner/Shaders"
        if [ -e "$destination" ] || [ -L "$destination" ]; then
            printf 'Shader staging path is already occupied: %s\n' "$destination" >&2
            exit 1
        fi
        ln -sh "$shaders" "$destination"
        staged="$destination"
        if [ "$suite" = AsciineMetalTests ]; then
            export ASCIINE_RUN_METAL=1
        else
            export ASCIINE_RUN_HOST=1
        fi
        ;;
    AsciineCLITests.*)
        test -x "$shaders" || { printf 'Expected an executable asciine-render binary: %s\n' "$shaders" >&2; exit 1; }
        export ASCIINE_RENDER_BIN="$shaders"
        ;;
esac

status=0
run_tests --skip-build --disable-xctest --filter "$filter" >"$report/executed" 2>&1 || status=$?
cat "$report/executed"
executed=$(awk '/^◇ Test .* started\.$/ && !/^◇ Test (case |run started)/ { count++ } END { print count+0 }' "$report/executed")
printf '%s selected %s, executed %s\n' "$suite" "$selected" "$executed"
if awk '$2 == "Test" && / skipped[:.]?( |$)/ { skipped = 1 } END { exit !skipped }' "$report/executed"; then
    printf 'Required integration suite %s reported a skipped test\n' "$suite" >&2
    exit 1
fi
test "$status" -eq 0 && test "$selected" -eq "$executed"
