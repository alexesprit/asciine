"""Check deterministic capture defaults and options at the CLI boundary."""

from pathlib import Path
from tempfile import TemporaryDirectory
import os
import subprocess

renderer = Path("build/asciine-render").resolve()
with TemporaryDirectory() as directory:
    frame = Path(directory) / "frame.png"
    args = [renderer, "--scene", "ocean-drive", "--seed", "7", "--scale", "1",
            "--size", "320x200", "--no-hud", "--times", "0", "--out", frame]

    def capture(*options, traffic=True):
        env = dict(os.environ, ASCIINE_OCEAN_NO_TRAFFIC="0" if traffic else "1")
        subprocess.run([*args, *options], env=env, check=True)
        return frame.read_bytes()

    midnight = capture()
    assert midnight == capture("--ocean-time", "00:00", "--rain-mode", "off")
    assert midnight != capture("--ocean-time", "12:00")
    assert midnight != capture("--rain-mode", "on")
    assert midnight != capture(traffic=False)
    assert subprocess.run([*args, "--size", "15x16"]).returncode == 2
