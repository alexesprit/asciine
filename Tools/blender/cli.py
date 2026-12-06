"""Launch the Blender asset command from ordinary Python."""

import os
from pathlib import Path
import subprocess
import sys

from Tools.blender.assets import blender_command


if __name__ == "__main__":
    blender = os.environ.get("BLENDER") or "/Applications/Blender.app/Contents/MacOS/Blender"
    worker = Path(__file__).with_name("export_assets.py")
    try:
        result = subprocess.run([*blender_command(blender), "--python", str(worker), "--", *sys.argv[1:]])
    except OSError as error:
        sys.exit(f"Could not start Blender at {blender}: {error}")
    sys.exit(result.returncode)
