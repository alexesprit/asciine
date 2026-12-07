"""Read and validate version-1 native raytrace captures."""

from collections import Counter
from dataclasses import dataclass
from enum import IntEnum
import json
import math
import struct
from typing import NamedTuple

BASE_PLANES = {
    "normal-depth.f32": "4f", "tags.u32": "I", "cells.rgba8": "4B",
    "attributes.f32": "4f", "effects.f32": "4f", "material-slots.u32": "I",
    "raw-attributes.f32": "4f",
}
TEMPORAL_PLANES = {
    "fresh-radiance.f32": "4f", "temporal-radiance.f32": "4f",
    "temporal-stats.f32": "4f", "temporal-events.u32": "I",
}
EVENTS = {
    0: ("Accepted", "#238447"),
    1: ("Reset or bootstrap", "#77798a"),
    2: ("Camera cut", "#b484ea"),
    3: ("Global lighting", "#01aab6"),
    4: ("Offscreen or clipped", "#326ece"),
    5: ("Identity or material", "#db383a"),
    6: ("Depth", "#e68716"),
    7: ("Normal", "#f0cc30"),
    8: ("Local RGB lighting", "#15d6ef"),
    9: ("Shadow blocker", "#ec55ab"),
    11: ("No eligible prior surface", "#a58a5f"),
}
NO_SURFACE = 11


class Outcome(IntEnum):
    ACCEPTED = 0
    PARTIAL = 1
    REJECTED = 2


class Event(NamedTuple):
    reason: int
    outcome: Outcome | None


def decode_event(word):
    reason, outcome = word & 255, word >> 8
    if word == NO_SURFACE:
        return Event(reason, None)
    if (reason == 0 and outcome == 0
            or reason in (8, 9) and outcome == 1
            or reason in EVENTS and reason not in (0, 9) and outcome == 2):
        return Event(reason, Outcome(outcome))
    raise ValueError(f"Unrecognized temporal event {word:#x}")


def count_events(events):
    return Counter(event for event in events if event.outcome is not None)


class HistoryStats(NamedTuple):
    age: float
    effective_paths: float
    variance: float
    prior_weight: float


@dataclass(frozen=True)
class TemporalLayers:
    fresh: list[tuple[float, float, float, float]]
    radiance: list[tuple[float, float, float, float]]
    stats: list[HistoryStats]
    events: list[Event]


@dataclass(frozen=True)
class Frame:
    tags: list[int]
    glyphs: list[int]
    luminance: list[float]


class Capture:
    def __init__(self, folder):
        self.folder = folder
        meta = json.loads((folder / "capture.json").read_text())
        if not isinstance(meta, dict) or type(meta.get("version")) is not int or meta["version"] != 1:
            raise ValueError(f"Unsupported raytrace capture version in {folder}")
        self.meta = meta

        def integer(key, low, high):
            value = meta.get(key)
            return type(value) is int and low <= value <= high

        def string(key):
            return isinstance(meta.get(key), str) and bool(meta[key])

        def sequence(key, check):
            return isinstance(meta.get(key), list) and all(check(v) for v in meta[key])

        if (meta.get("temporal") not in ("off", "bounded")
                or not all(integer(k, 1, 8192) for k in ("cols", "rows"))
                or not all(integer(k, 1, 2**31 - 1) for k in ("width", "height"))
                or not integer("frame", 0, 2**31 - 1)
                or not integer("samples", 1, 2**32 - 1)
                or not all(integer(k, 0, 2**32 - 1) for k in ("sceneSeed", "traceSeed"))
                or not all(string(k) for k in ("scene", "device", "composite"))
                or not sequence("arguments", lambda v: isinstance(v, str))
                or meta["arguments"][1:2] != ["raytrace"]
                or not sequence("camera", lambda v: type(v) in (int, float) and math.isfinite(v))
                or len(meta["camera"]) != 17
                or type(meta.get("freshOnly")) is not bool
                or (meta["freshOnly"] and meta["temporal"] != "bounded")
                or (meta["temporal"] == "bounded" and meta["samples"] not in (1, 2, 4))):
            raise ValueError(f"Invalid raytrace capture manifest in {folder}")

        self.cells = meta["cols"] * meta["rows"]
        self.planes = BASE_PLANES if meta["temporal"] == "off" else BASE_PLANES | TEMPORAL_PLANES
        if (not sequence("planes", lambda v: isinstance(v, str))
                or sorted(meta["planes"]) != sorted(self.planes)):
            raise ValueError(f"Incompatible raytrace plane list in {folder}")
        for name, code in self.planes.items():
            if (folder / name).stat().st_size != self.cells * struct.calcsize("<" + code):
                raise ValueError(f"Incorrect size for {folder / name}")

    def plane(self, name):
        spec = struct.Struct("<" + self.planes[name])
        data = (self.folder / name).read_bytes()
        if len(data) != self.cells * spec.size:
            raise ValueError(f"Incorrect size for {self.folder / name}")
        return spec.iter_unpack(data)

    def frame(self):
        tags = [tag for tag, in self.plane("tags.u32")]
        glyphs = [glyph for _, _, _, glyph in self.plane("cells.rgba8")]
        luminance = [a * (0.2126 * r + 0.7152 * g + 0.0722 * b)
                     for r, g, b, a in self.plane("raw-attributes.f32")]
        if not all(math.isfinite(y) and y >= 0 for y in luminance):
            raise ValueError(f"Invalid linear luminance in {self.folder}")
        return Frame(tags, glyphs, luminance)

    def events(self):
        return [decode_event(word) for word, in self.plane("temporal-events.u32")]

    def temporal_layers(self):
        if self.meta["temporal"] != "bounded":
            raise ValueError(f"Bounded temporal diagnostics required in {self.folder}")
        fresh = list(self.plane("fresh-radiance.f32"))
        radiance = list(self.plane("temporal-radiance.f32"))
        stats = [HistoryStats(*pixel) for pixel in self.plane("temporal-stats.f32")]
        events = self.events()
        for incoming, output, stat, event in zip(fresh, radiance, stats, events, strict=True):
            if (not all(math.isfinite(value) and value >= 0 for value in (*incoming, *output, *stat))
                    or incoming[3] != output[3] or incoming[3] != int(event.outcome is not None)
                    or stat.prior_weight > 1):
                raise ValueError(f"Invalid temporal diagnostics in {self.folder}")
        return TemporalLayers(fresh, radiance, stats, events)
