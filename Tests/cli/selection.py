"""Exercise the wallpaper selection command with a temporary user store."""

import os
from pathlib import Path
import plistlib
import subprocess
import tempfile

cli = Path(__file__).resolve().parents[2] / "Tools/asciine"

with tempfile.TemporaryDirectory() as tmp:
    home = Path(tmp).resolve()
    saver = home / "Screen Savers/Asciine.saver"
    saver.mkdir(parents=True)
    store = home / "Library/Application Support/com.apple.wallpaper/Store/Index.plist"
    store.parent.mkdir(parents=True)
    wallpaper = {"Content": {"Choices": [{"Provider": "test.wallpaper"}]}}
    linked = {"Type": "linked", "Linked": wallpaper}
    original = plistlib.dumps({
        "Displays": {"linked": linked, "desktopOnly": {"Desktop": wallpaper}},
        "Spaces": {"linked": linked},
    })
    store.write_bytes(original)

    # Keep the command's WallpaperAgent restart inside the fixture.
    killall = home / "killall"
    killall.write_text("#!/bin/sh\nexit 0\n")
    killall.chmod(0o755)
    env = dict(os.environ, HOME=str(home), PATH=f"{home}:{os.environ['PATH']}")
    subprocess.run([cli, "use", saver], env=env, check=True, stdout=subprocess.DEVNULL)

    updated = plistlib.loads(store.read_bytes())
    for group in ("Displays", "Spaces"):
        entry = updated[group]["linked"]
        assert entry["Type"] == "individual" and "Linked" not in entry
        assert entry["Desktop"]["Content"] == wallpaper["Content"]
        choice, = entry["Idle"]["Content"]["Choices"]
        assert plistlib.loads(choice["Configuration"])["module"]["relative"] == saver.as_uri()
    assert updated["Displays"]["desktopOnly"] == {"Desktop": wallpaper}
    assert Path(str(store) + ".asciine-backup").read_bytes() == original
