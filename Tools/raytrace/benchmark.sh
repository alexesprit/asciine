#!/bin/bash
# Run from the repository root, after make raytrace.
set -eo pipefail
out=${1:?Usage: Tools/raytrace/benchmark.sh NEW_OUTPUT_DIRECTORY}
mkdir "$out"

run() {
    local name=$1
    shift
    echo "$name"
    build/asciine-render raytrace --seed 7 --time 7.25 --benchmark-trial "$@" > "$out/$name.json"
}

for size in 1080x680 3840x2160; do
    for density in normal denser; do
        grid=(--size "$size")
        if [[ $density == denser ]]; then grid+=(--denser); fi
        for mode in raster path-tracing; do
            quality=()
            if [[ $mode == path-tracing ]]; then quality+=(--samples 4 --bounces 2); fi
            run "spheres-$size-$density-$mode" --scene spheres --mode "$mode" "${grid[@]}" "${quality[@]}"
            run "ocean-day-$size-$density-$mode" --scene ocean-drive --mode "$mode" \
                --time-of-day 12:00 --rain-mode off --freeze "${grid[@]}" "${quality[@]}"
            run "ocean-wet-$size-$density-$mode" --scene ocean-drive --mode "$mode" \
                --time-of-day 00:00 --moon-phase 0.52 --rain-mode on "${grid[@]}" "${quality[@]}"
        done
    done
done
for scene in spheres ocean-drive; do
    extra=()
    if [[ $scene == ocean-drive ]]; then extra+=(--time-of-day 00:00 --rain-mode on); fi
    for samples in 1 4 16; do
        for filter in off adaptive; do
            run "$scene-4k-s$samples-$filter" --scene "$scene" --mode path-tracing --size 3840x2160 --denser \
                --freeze --samples "$samples" --bounces 2 --denoise "$filter" "${extra[@]}"
        done
    done
    run "$scene-4k-depth4" --scene "$scene" --mode path-tracing --size 3840x2160 --denser \
        --samples 4 --bounces 4 "${extra[@]}"
done
