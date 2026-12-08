"""Export or check saved scene assets in a single Blender process."""

import argparse
from pathlib import Path
import sys
from tempfile import TemporaryDirectory

import bpy

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
from Tools.blender.assets import export_loaded
from Tools.blender.scenes import SCENES


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("scene", choices=SCENES)
    parser.add_argument("--check", action="store_true", help="Compare exports with the runtime files.")
    parser.add_argument("--output", type=Path, help="Override the destination for one explicit source.")
    parser.add_argument("sources", type=Path, nargs="*", help="Saved .blend files (default: all scene assets).")
    options = parser.parse_intermixed_args(sys.argv[sys.argv.index("--") + 1 :])
    if options.output and (options.check or len(options.sources) != 1):
        parser.error("--output requires one explicit source and cannot be used with --check")

    scene = SCENES[options.scene]
    sources = options.sources or scene.discover()
    if not sources:
        raise ValueError(f"No Blender assets found in {scene.sources}.")

    stale = []
    with TemporaryDirectory() as directory:
        for source in sources:
            source = source.resolve()
            if source.suffix != ".blend" or not source.is_file():
                raise ValueError(f"Expected a saved .blend file: {source}")
            try:
                bpy.ops.wm.open_mainfile(filepath=str(source), load_ui=False, use_scripts=False)
                if options.check:
                    runtime = scene.output_for(source)
                    candidate = export_loaded(scene, source, Path(directory) / runtime.name)
                    if not runtime.is_file() or candidate.read_bytes() != runtime.read_bytes():
                        stale.append(str(runtime))
                else:
                    export_loaded(scene, source, options.output)
            except Exception as error:
                raise ValueError(f"{source}: {error}") from error
    if stale:
        raise ValueError("Missing or stale runtime assets:\n" + "\n".join(stale))
    print(f"{len(sources)} {options.scene} assets {'are current' if options.check else 'exported'}.")


if __name__ == "__main__":
    main()
