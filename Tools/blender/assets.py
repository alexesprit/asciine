"""Source discovery, runtime path mapping, and validated asset publication."""

from dataclasses import dataclass
from importlib import import_module
import json
from pathlib import Path
from tempfile import TemporaryDirectory


@dataclass(frozen=True)
class AssetScene:
    sources: Path
    runtime: Path
    extension: str
    exporter: str

    def discover(self):
        return sorted(path for path in self.sources.rglob("*.blend") if path.is_file() and not path.is_symlink())

    def asset_id(self, source):
        if source.suffix != ".blend" or not source.is_file():
            return None
        if not source.is_relative_to(self.sources):
            if self.sources.is_dir() and any(parent.samefile(self.sources) for parent in source.parents):
                raise ValueError(f"Use the exact on-disk spelling of {self.sources} in {source}.")
            return None
        relative = source.relative_to(self.sources)
        require_exact_path(source, self.sources)
        return relative.with_suffix("").as_posix()

    def output_for(self, source):
        asset_id = self.asset_id(source)
        if asset_id is None:
            return source.with_suffix(self.extension)
        output = self.runtime / (asset_id + self.extension)
        require_exact_path(output, self.runtime.parent)
        return output


def require_exact_path(path, root):
    for part in path.relative_to(root).parts:
        child = root / part
        if child.exists() and not any(entry.name == part for entry in root.iterdir()):
            raise ValueError(f"Use the exact on-disk spelling of {path}.")
        root = child


def format_json(document):
    """Encode an ordered JSON object with one entry per line in top-level arrays."""
    sections = []
    for key, value in document.items():
        if isinstance(value, list) and value:
            entries = ",\n    ".join(json.dumps(item, allow_nan=False) for item in value)
            code = f"[\n    {entries}\n  ]"
        else:
            code = json.dumps(value, allow_nan=False)
        sections.append(f"  {json.dumps(key)}: {code}")
    return ("{\n" + ",\n".join(sections) + "\n}\n").encode("utf-8")


def write_atomic(output, contents, validate):
    output.parent.mkdir(parents=True, exist_ok=True)
    with TemporaryDirectory(prefix=".export-", dir=output.parent) as directory:
        candidate = Path(directory) / "candidate.tmp"
        candidate.write_bytes(contents)
        validate(candidate)
        candidate.replace(output)


def export_loaded(scene, source, output=None):
    """Publish the scene adapter's encoding of the currently loaded Blender file."""
    output = output or scene.output_for(source)
    if output.resolve().suffix.lower() == ".blend" or output.suffix.lower() == ".blend":
        raise ValueError(f"An export cannot overwrite a .blend source: {output}")
    asset_id = scene.asset_id(source)
    adapter = import_module(scene.exporter)
    contents = adapter.encode(source)
    write_atomic(output, contents, lambda candidate: adapter.validate(candidate, asset_id))
    print(f"Exported {source.name} to {output}.")
    return output


def blender_command(executable):
    return [str(executable), "--background", "--factory-startup", "--disable-autoexec", "--python-exit-code", "1"]
