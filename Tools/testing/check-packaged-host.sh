#!/bin/sh
set -eu

sandbox=$(mktemp -d "$PWD/build/lifecycle.XXXXXX")
trap 'rm -r "$sandbox"' EXIT

settings="$sandbox/settings.plist"
if [ "$1" = "--foreground" ]; then
    build/asciine-lifecycle-check --settings "$settings" --foreground
    exit 0
fi

saver=$1
smoke() {
    result=0
    output=$(build/asciine-host "$saver" --settings "$settings" --require-backend "$backend" "$@") || result=$?
    printf '%s\n' "$output"
    test "$result" -eq 0 || return "$result"
    case "$output" in
        *'configure sheet: yes'*'AppKit inactive; windows unordered and without focus'*) ;;
        *) printf '%s\n' 'Packaged host did not verify its configure sheet and non-interactive window state.' >&2; return 1 ;;
    esac
}

if [ "${2:-}" = "--path-tracing" ]; then
    build/asciine-lifecycle-check --settings "$settings" --path-tracing
    backend=gpu
    for scene in aquarium spheres ocean-drive; do
        plutil -create xml1 "$settings"
        plutil -insert backend -string gpu "$settings"
        plutil -insert technique -string path-tracing "$settings"
        plutil -insert scene -string "$scene" "$settings"
        smoke --require-technique path-tracing --frames 30
        smoke --require-technique path-tracing --preview --frames 30
    done
    smoke --require-technique path-tracing --layout Tests/layouts/laptop.json --frames 30
    exit 0
fi

build/asciine-lifecycle-check --settings "$settings"
for speed in 0 101 1e22 nan; do
    result=0
    output=$(build/asciine-host "$saver" --weather-speed "$speed" --frames 5 2>&1) || result=$?
    test "$result" -eq 1
    case "$output" in
        *'Expected --weather-speed in (0, 100].'*) ;;
        *) printf '%s\n' "$output" >&2; exit 1 ;;
    esac
done

for backend in cpu gpu; do
    plutil -create xml1 "$settings"
    plutil -insert backend -string "$backend" "$settings"
    plutil -insert scene -string aquarium "$settings"
    printf 'Packaged %s backend\n' "$backend"
    smoke --require-technique rasterization --preview --frames 30
    smoke --require-technique rasterization --frames 30
    smoke --require-technique rasterization --layout Tests/layouts/laptop.json --frames 8
done

# Verify automated host modes default to isolated ephemeral settings (not persistent dev settings)
# and clean up their temporary directory, while explicit --env development reads dev settings.
isolated_home="$sandbox/home"
isolated_tmp="$sandbox/tmp"
dev_dir="$isolated_home/Library/Application Support/io.github.alexesprit.asciine/development"
mkdir -p "$dev_dir" "$isolated_tmp"
dev_plist="$dev_dir/settings.plist"
plutil -create xml1 "$dev_plist"
plutil -insert backend -string gpu "$dev_plist"
plutil -insert scene -string spheres "$dev_plist"
before_dev=$(shasum -a 256 "$dev_plist")

CFFIXED_USER_HOME="$isolated_home" TMPDIR="$isolated_tmp" \
    build/asciine-host "$saver" --frames 5 --require-backend cpu >/dev/null
CFFIXED_USER_HOME="$isolated_home" TMPDIR="$isolated_tmp" \
    build/asciine-host "$saver" --preview --frames 5 --require-backend cpu >/dev/null
test -z "$(find "$isolated_tmp" -maxdepth 1 -name 'asciine-host-*')"
after_dev=$(shasum -a 256 "$dev_plist")
test "$before_dev" = "$after_dev"

CFFIXED_USER_HOME="$isolated_home" TMPDIR="$isolated_tmp" \
    build/asciine-host "$saver" --env development --frames 5 --require-backend gpu >/dev/null
if env -u CFFIXED_USER_HOME build/asciine-host "$saver" --fps-trial cpu >/dev/null 2>&1; then
    echo "Expected --fps-trial without CFFIXED_USER_HOME to fail" >&2
    exit 1
fi
if CFFIXED_USER_HOME="$isolated_home" build/asciine-host "$saver" --fps-trial cpu --env development >/dev/null 2>&1; then
    echo "Expected --fps-trial with --env to fail" >&2
    exit 1
fi
echo "Host settings isolation and ephemeral cleanup passed."
