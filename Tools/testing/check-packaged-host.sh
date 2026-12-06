#!/bin/sh
set -eu

saver=$1
home=$(mktemp -d "$PWD/build/lifecycle.XXXXXX")
trap 'rm -r "$home"' EXIT
export CFFIXED_USER_HOME="$home"
build/asciine-lifecycle-check

settings="$home/Library/Application Support/io.github.alexesprit.asciine/settings.plist"
mkdir -p "$(dirname "$settings")"
smoke() {
    result=0
    output=$(build/asciine-host "$saver" --require-backend "$backend" "$@") || result=$?
    printf '%s\n' "$output"
    test "$result" -eq 0
    case "$output" in
        *'configure sheet: yes'*) ;;
        *) return 1 ;;
    esac
}

for backend in cpu gpu; do
    plutil -create xml1 "$settings"
    plutil -insert backend -string "$backend" "$settings"
    plutil -insert scene -string aquarium "$settings"
    printf 'Packaged %s backend\n' "$backend"
    smoke --preview --frames 30
    smoke --frames 30
    smoke --layout Tests/layouts/laptop.json --frames 8
done
