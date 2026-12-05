"""Exercise format-1 owner decoding without creating a Metal device."""

import json
from pathlib import Path
import struct
import subprocess
import tempfile
import zlib

root = Path(__file__).resolve().parents[2]
command = [root / "build/asciine-render", "snapshot", "inspect"]

with tempfile.TemporaryDirectory() as tmp:
    capture = Path(tmp)
    fixture = dict(backend="gpu", preset="test", seed=7, tick=90, ticksPerSecond=60,
                   width=3, height=2, cols=2, rows=1, cellWidth=2, cellHeight=2,
                   scale=1, lowest=0, denser=False)
    frame = dict(input=fixture, camera=[0] * 16)
    (capture / "manifest.json").write_text(json.dumps(
        dict(format=1, revision="fixture", system="test", device="test", frames=[frame])))
    # Background followed by a shaded cell owned by 0x1234.
    raw = (bytes([0, 1, 0, 0, 0, 2, 0x34, 0x12]) + struct.pack("<4f", 0, 1, 0, 0.75)
           + bytes(24) + bytes([0, ord("#") - 32, 0, 0, 0, 12, 34, 56]) + bytes(8 + 24))
    compressor = zlib.compressobj(wbits=-15)
    (capture / "gpu-test-90.stages.zlib").write_bytes(compressor.compress(raw) + compressor.flush())
    args = command + [capture, "--backend", "gpu", "--tick", "90", "--owner"]
    result = subprocess.check_output(args + ["4660"], cwd=tmp, text=True)
    for expected in ("Visible cells: 1 of 2", "#0C2238 (1)", "Glyph counts: # 1", "0.750 / 0.750 / 0.750"):
        assert expected in result, result
    png = (capture / "gpu-test-90-owner-4660/inspection.png").read_bytes()
    assert struct.unpack(">II", png[16:24]) == (6, 2)
    assert "Visible cells: 0 of 2" in subprocess.check_output(args + ["0"], cwd=tmp, text=True)
    assert subprocess.run(args + ["4660"], cwd=tmp, capture_output=True).returncode != 0
