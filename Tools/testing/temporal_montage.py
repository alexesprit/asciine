#!/usr/bin/env python3
"""Make a nine-panel HTML diagnostic from a saved raytrace frame."""

import argparse
from html import escape
import math
from pathlib import Path
import shutil
import struct
import zlib

from temporal_capture import Capture, EVENTS, Outcome, count_events

PALETTE = ((13, 13, 51), (26, 115, 217), (38, 204, 115), (242, 217, 38), (242, 38, 26))
GRADIENT = ",".join(f"#{r:02x}{g:02x}{b:02x}" for r, g, b in PALETTE)


def heat(value):
    pos = max(0, min(4, value * 4))
    i = min(3, int(pos))
    return tuple(round(a + (b - a) * (pos - i)) for a, b in zip(PALETTE[i], PALETTE[i + 1]))


def axis(label, ticks, scale):
    markers = "".join(f'<span style="left:{scale(v)*100:.2f}%">{v:g}</span>' for v in ticks)
    return f'<div class="bar"></div><div class="ticks">{markers}</div><small>{label}</small>'


def write_png(path, width, height, pixels):
    def chunk(tag, data):
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data))

    rgb = b"".join(bytes(p) for p in pixels)
    assert len(rgb) == width * height * 3
    rows = b"".join(b"\x00" + rgb[i:i+width*3] for i in range(0, len(rgb), width*3))
    path.write_bytes(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">2I5B", width, height, 8, 2, 0, 0, 0))
                     + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b""))


def montage(folder, output, exposure, composite=None):
    capture = Capture(folder)
    meta = capture.meta
    layers = capture.temporal_layers()
    w, h = meta["cols"], meta["rows"]
    composite = composite or Path(meta["composite"])
    if not composite.is_file():
        raise ValueError(f"Missing composite {composite}. Pass --composite to locate a moved capture.")
    output.mkdir(parents=True, exist_ok=False)
    covered = [event.outcome is not None for event in layers.events]
    age = lambda x: math.log2(1 + x) / math.log2(65)
    ess = lambda x: math.log2(1 + x) / math.log2(129)
    variance = lambda x: math.log10(1 + 100 * x) / 3
    to_rgb = lambda c: tuple(bytes.fromhex(c.lstrip("#")))
    outputs = [
        ("History age", [heat(age(s.age)) for s in layers.stats], axis("Frames · log · clips at 64", [0, 2, 8, 24, 64], age)),
        ("Nominal effective paths", [heat(ess(s.effective_paths)) for s in layers.stats],
         axis("Paths · log · clips at 128", [0, 3, 16, 48, 128], ess)),
        ("History events", [to_rgb(EVENTS[event.reason][1]) for event in layers.events], "<small>Event and outcome key below</small>"),
        ("Applied prior weight", [heat(s.prior_weight) for s in layers.stats], axis("Fraction of output", [0, .25, .5, .75, 1], float)),
        ("Luminance variance estimate", [heat(variance(s.variance)) for s in layers.stats],
         axis("Linear luminance² · log · clips at 9.99", [0, .03, .2, 1.5, 9.99], variance)),
        ("Fresh samples per cell", [heat(meta["samples"] / 4)] * (w * h),
         axis("spp · clips at 4", [0, 1, 2, 3, 4], lambda x: x / 4)),
    ]

    def tone(pixels):
        def channel(c):
            v = max(0, c * exposure)
            return round(255 * (v / (1 + v)) ** (1 / 2.2))
        return [tuple(channel(x) for x in px[:3]) for px in pixels]

    caption = f"<small>Exposure ×{exposure:g} · HDR compressed with x/(1+x)</small>"
    outputs += [("Fresh radiance", tone(layers.fresh), caption), ("Temporal radiance", tone(layers.radiance), caption)]
    sections = []
    for i, (title, pixels, legend) in enumerate(outputs):
        name = f"panel-{i+1}.png"
        write_png(output / name, w, h, (rgb if valid else (0, 0, 0) for rgb, valid in zip(pixels, covered, strict=True)))
        sections.append(f'<figure><figcaption>{title}</figcaption><img src="{name}" alt="{title}">{legend}</figure>')
    shutil.copyfile(composite, output / "composite.png")
    sections.append('<figure><figcaption>Final ASCII</figcaption><img src="composite.png" alt="Final ASCII"></figure>')
    counts = count_events(layers.events)
    legend = "".join(
        f'<li><i style="background:{color}"></i>{label} '
        f'<b>{"/".join(str(counts[reason, outcome]) for outcome in Outcome)}</b></li>'
        for reason, (label, color) in EVENTS.items()
    )
    legend += f'<li><i style="background:black"></i>No traced surface <b>{covered.count(False)}</b></li>'
    title = f'{meta["scene"]} · frame {meta["frame"]} · seed {meta["sceneSeed"]} · {meta["samples"]} spp'
    if meta["freshOnly"]:
        title += " · fresh-only control (age, paths and events describe the maintained history)"
    (output / "index.html").write_text(f"""<!doctype html><html lang="en"><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>{escape(title)}</title><style>
body{{margin:0;background:var(--background,#fff);color:var(--foreground,#171717);font:14px system-ui}}
h2{{font-size:16px;margin:0 0 .6em}}.grid{{display:grid;grid-template-columns:repeat(3,minmax(0,1fr));gap:8px}}
figure{{margin:0;background:var(--card,#eee);border:1px solid var(--border,#ccc);border-radius:6px;overflow:hidden}}
figcaption{{padding:6px;font-size:clamp(9px,2vw,13px);font-weight:650}}
img{{display:block;width:100%;aspect-ratio:{meta["width"]}/{meta["height"]};image-rendering:pixelated}}
small{{display:block;padding:4px 6px;font-size:10px}}
.bar,.ticks{{margin:5px 14px 0;height:6px;border-radius:2px}}.bar{{background:linear-gradient(90deg,{GRADIENT})}}
.ticks{{position:relative;height:11px}}.ticks span{{position:absolute;transform:translateX(-50%);font-size:9px}}
ul{{list-style:none;padding:0;display:flex;flex-wrap:wrap;gap:4px 12px;font-size:11px}}
li i{{display:inline-block;width:9px;height:9px;margin-right:4px;border:1px solid var(--border,#aaa)}}
</style><h2>{escape(title)}</h2><div class="grid">{''.join(sections)}</div>
<p>Event counts show accepted / partially limited by lighting / fully rejected. Nominal effective paths describe weight
concentration. Neighboring cells can share reprojected contributions.</p><ul>{legend}</ul></html>
""")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("capture", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--exposure", type=float, default=1)
    parser.add_argument("--composite", type=Path)
    args = parser.parse_args()
    if not math.isfinite(args.exposure) or args.exposure <= 0:
        parser.error("exposure must be positive and finite")
    montage(args.capture, args.output, args.exposure, args.composite)


if __name__ == "__main__":
    main()
