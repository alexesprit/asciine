"""Offline metrics for matched raytrace frames."""

from dataclasses import dataclass, fields


@dataclass
class Measurement:
    covered: int = 0
    squared_error: float = 0
    signed_error: float = 0
    stable_tags: int = 0
    stable_glyphs: int = 0
    extra_glyph_flips: int = 0
    residual_step_squared: float = 0
    changed_lighting: int = 0
    signed_lag: float = 0
    tag_changes: int = 0
    tag_change_squared: float = 0
    region_cells: int = 0
    region_squared: float = 0

    def add(self, other):
        for field in fields(self):
            setattr(self, field.name, getattr(self, field.name) + getattr(other, field.name))


def measure(current, reference, previous=None, prior_ref=None, region=None):
    """Measure covered cells. An optional region predicate receives the cell index and tag."""
    if current.tags != reference.tags:
        raise ValueError("Candidate and reference primary coverage differ")
    result = Measurement()
    for i, tag in enumerate(current.tags):
        if not tag:
            continue
        error = current.luminance[i] - reference.luminance[i]
        squared = error * error
        result.covered += 1
        result.squared_error += squared
        result.signed_error += error
        if region is not None and region(i, tag):
            result.region_cells += 1
            result.region_squared += squared
        if previous is None:
            continue
        if prior_ref.tags[i] != tag:
            result.tag_changes += 1
            result.tag_change_squared += squared
            continue
        result.stable_tags += 1
        delta = current.luminance[i] - previous.luminance[i]
        ref_delta = reference.luminance[i] - prior_ref.luminance[i]
        result.residual_step_squared += (delta - ref_delta) ** 2
        if abs(ref_delta) > max(0.035, 0.12 * max(reference.luminance[i], prior_ref.luminance[i])):
            result.changed_lighting += 1
            result.signed_lag -= error if ref_delta > 0 else -error
        if reference.glyphs[i] == prior_ref.glyphs[i]:
            result.stable_glyphs += 1
            result.extra_glyph_flips += current.glyphs[i] != previous.glyphs[i]
    return result
