# README showcase captures

The showcase was captured from source revision `1d34213` on an Apple M5 Pro with macOS 26.6.2. All three scenes used the offscreen Metal path tracer with the saver preset, which uses four fresh samples per cell, two bounces, bounded temporal accumulation, and adaptive glyph stabilization. Each capture used 1280×720 pixels, backing scale 1, character scale 1, Classic glyphs, scene seed 7, and the HUD disabled. That produced a 214×60 character grid with 6×12 pixel cells. [Renderer and preset](../scene-rendering.md#select-metal-path-tracing)

| Scene | Simulation start | Time of day and weather | Duration | Frame rate | PNG source frame |
| --- | ---: | --- | ---: | ---: | ---: |
| Aquarium | 7 s | Fixed 12:00 | 8 s | 30 fps | 185 |
| Spheres | 3 s | No scene clock or weather | 8 s | 30 fps | 140 |
| Ocean Drive, dusk | 9 s | Fixed 18:20, partly cloudy | 5 s | 30 fps | 104 |
| Ocean Drive, storm | 9 s | Fixed 00:00, heavy rain | 6 s | 30 fps | — |

Simulation starts are the values passed to `--video`. The tool advances the scene at the capture frame rate and steps once more before drawing the first frame. Frame numbers are zero-based within each capture. Both Ocean Drive segments start from separate simulations using the same seed.

## Record and encode

Run these commands from the repository root in Bash with FFmpeg (including `libx264`) and ImageMagick available. The commands use the recovered capture and encoding options and write into the ignored `build/showcase/` directory. Use a fresh output directory if those filenames already exist. The MP4s contain only video. FFmpeg encodes H.264 at CRF 19 with the `slow` preset, `yuv420p` pixel format, and fast-start MP4 layout.

```bash
set -euo pipefail
make build/asciine-render
mkdir -p build/showcase

capture() {
  local scene="$1" range="$2" filename="$3" still="$4" frame="$5"
  shift 5
  build/asciine-render --scene "$scene" --backend gpu --technique path-tracing \
    --size 1280x720 --scale 1 --cell-scale 1 --glyph-style classic --seed 7 --no-hud \
    "$@" --video "$range" |
    ffmpeg -hide_banner -loglevel error -nostdin \
      -f rawvideo -pixel_format bgra -video_size 1280x720 -framerate 30 -i pipe:0 \
      -map 0:v -c:v libx264 -preset slow -crf 19 -pix_fmt yuv420p -movflags +faststart "$filename" \
      -map 0:v -vf "select=eq(n\\,$frame)" -frames:v 1 -c:v png -pix_fmt rgb24 -update 1 "$still"
}

capture aquarium 7,8,30 build/showcase/aquarium.mp4 build/showcase/aquarium-initial.png 130 \
  --time-of-day 12:00
capture spheres 3,8,30 build/showcase/spheres.mp4 build/showcase/spheres-raw.png 140
capture ocean-drive 9,5,30 build/showcase/sunset.mp4 build/showcase/ocean-drive-raw.png 104 \
  --time-of-day 18:20 --weather-preset partly-cloudy
capture ocean-drive 9,6,30 build/showcase/rain.mp4 build/showcase/rain-preview.png 115 \
  --time-of-day 00:00 --weather-preset heavy-rain

ffmpeg -hide_banner -loglevel error -nostdin -f concat -safe 0 \
  -i <(printf "file '%s'\n" "$PWD/build/showcase/sunset.mp4" "$PWD/build/showcase/rain.mp4") \
  -c copy -movflags +faststart build/showcase/ocean-drive.mp4
```

The Ocean Drive edit is a hard cut from dusk to the storm at 5 seconds. The concatenation copies both encoded streams into the final 11-second MP4.

## Export the PNG previews

The Spheres and Ocean Drive previews came from the raw BGRA stream during recording, before H.264 encoding. The final Aquarium preview came from a second offscreen pass with the same capture options. Four frames were extracted in that pass, and the first one replaced the initial preview.

```bash
build/asciine-render --scene aquarium --backend gpu --technique path-tracing \
  --size 1280x720 --scale 1 --cell-scale 1 --glyph-style classic --seed 7 --no-hud \
  --time-of-day 12:00 --video 7,8,30 |
  ffmpeg -hide_banner -loglevel error -nostdin \
    -f rawvideo -pixel_format bgra -video_size 1280x720 -framerate 30 -i pipe:0 \
    -vf 'select=eq(n\,185)+eq(n\,204)+eq(n\,219)+eq(n\,234)' -fps_mode passthrough \
    -pix_fmt rgb24 build/showcase/aquarium-final-%02d.png

magick build/showcase/aquarium-final-01.png -strip -define png:compression-level=9 \
  -define png:compression-filter=5 PNG24:build/showcase/aquarium.png
magick build/showcase/spheres-raw.png -strip -define png:compression-level=9 \
  -define png:compression-filter=5 PNG24:build/showcase/spheres.png
magick build/showcase/ocean-drive-raw.png -strip -define png:compression-level=9 \
  -define png:compression-filter=5 PNG24:build/showcase/ocean-drive.png
```

PNG optimization preserved the original RGB pixels. Exact file hashes can vary with the Metal device, OS, and encoder versions. The original FFmpeg container metadata records `Lavf63.1.102`. The compressed PNGs do not record the ImageMagick build version.
