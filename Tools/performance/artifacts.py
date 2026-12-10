"""Build and verify standalone renderer artifacts."""

import errno
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time

BUILD_COMMAND = ["make", "-j4", "build/asciine-render", "SWIFTPM_FLAGS=--disable-sandbox -j 4"]
SCHEMA = 1
SUPPORTED_SCHEMAS = {2}
MEASUREMENT = 1


def command(args, directory=None, env=None):
    return subprocess.run(args, cwd=directory, env=env, check=True, stdout=subprocess.PIPE).stdout


def git(repo, *args):
    return command(["git", *args], repo)


def write_json(path, value):
    path.write_text(json.dumps(value, indent=2, sort_keys=True, allow_nan=False) + "\n")


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def identity(inputs):
    return hashlib.sha256(json.dumps(inputs, sort_keys=True).encode()).hexdigest()


def runtime_manifest(directory):
    files = [directory / "asciine-render"]
    for name, suffix in (("Shaders", ".metallib"), ("OceanDrive", ".json")):
        folder = directory / name
        entries = sorted(folder.rglob("*" + suffix))
        if folder.is_symlink() or not entries:
            raise ValueError(f"Incomplete {name} in {directory}")
        files.extend(entries)
    if not (directory / "Shaders/ASCII.metallib").is_file():
        raise ValueError(f"Missing ASCII shader in {directory}")
    if any(not path.is_file() or path.is_symlink() or not path.resolve().is_relative_to(directory) for path in files):
        raise ValueError(f"Invalid artifact contents in {directory}")
    return {str(path.relative_to(directory)): digest(path) for path in files}


def check_protocol(protocol):
    if (
        type(protocol.get("schemaVersion")) is not int
        or protocol["schemaVersion"] not in SUPPORTED_SCHEMAS
        or type(protocol.get("measurementVersion")) is not int
        or protocol["measurementVersion"] != MEASUREMENT
    ):
        raise ValueError(f"Unsupported offscreen benchmark protocol {protocol!r}")


def validate(directory):
    directory = directory.resolve()
    receipt = json.loads((directory / "artifact.json").read_text())
    inputs = receipt["inputs"]
    if (
        receipt["artifactSchema"] != SCHEMA
        or receipt["cacheKey"] != identity(inputs)
        or len(inputs["revision"]) not in (40, 64)
        or any(c not in "0123456789abcdef" for c in inputs["revision"])
        or not isinstance(inputs["status"], str)
        or not inputs["sourceHash"]
        or not inputs["toolchain"]
        or not inputs["buildCommand"]
    ):
        raise ValueError(f"Invalid artifact provenance in {directory}")
    check_protocol(receipt["protocol"])
    if runtime_manifest(directory) != receipt["files"]:
        raise ValueError(f"Artifact executable, shaders or assets changed in {directory}")
    return receipt


def environment():
    return {key: os.environ[key] for key in ("PATH", "HOME", "TMPDIR") if key in os.environ} | {"LC_ALL": "C"}


def toolchain(env):
    commands = {
        "xcode": ["xcodebuild", "-version"],
        "swift": ["xcrun", "swiftc", "--version"],
        "metal": ["xcrun", "-sdk", "macosx", "metal", "--version"],
        "sdk": ["xcrun", "--sdk", "macosx", "--show-sdk-path"],
        "sdkBuild": ["xcrun", "--sdk", "macosx", "--show-sdk-build-version"],
        "architecture": ["uname", "-m"],
    }
    return {"developerDir": env["DEVELOPER_DIR"]} | {
        key: command(args, env=env).decode().strip() for key, args in commands.items()
    }


def worktree_snapshot(repo, destination):
    # Hash the bytes sent to the build, including the index/worktree distinction
    # recorded separately by git status. Ignored outputs never enter this snapshot.
    names = set(git(repo, "ls-files", "-z", "--cached", "--others", "--exclude-standard").split(b"\0")) - {b""}
    entries = []
    for name in sorted(names):
        relative = os.fsdecode(name)
        source, target = repo / relative, destination / relative
        if source.is_symlink():
            target.parent.mkdir(parents=True, exist_ok=True)
            link = os.readlink(source)
            if not source.resolve().is_relative_to(repo):
                raise ValueError(f"Source symlink escapes the repository: {relative}")
            target.symlink_to(link)
            entries.append((relative, "symlink", link))
        elif source.is_file():
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(source, target)
            entries.append((relative, target.stat().st_mode & 0o111, digest(target)))
        elif source.exists():
            raise ValueError(f"Unsupported source entry {relative}; use a standalone source tree")
    return identity(entries)


def build_artifact(repo, cache, revision=None, *, build_env=None, tools=None):
    """Snapshot a revision or working tree and publish a content-keyed artifact atomically."""
    started = time.monotonic()
    if build_env is None:
        build_env = environment()
        build_env["DEVELOPER_DIR"] = os.environ.get("DEVELOPER_DIR") or command(["xcode-select", "-p"]).decode().strip()
    if tools is None:
        tools = toolchain(build_env)
    commit = git(repo, "rev-parse", "--verify", "--end-of-options", (revision or "HEAD") + "^{commit}").decode().strip()
    status = "" if revision else git(repo, "status", "--porcelain=v1", "--untracked-files=all").decode()
    cache.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="build-", dir=cache) as temporary:
        scratch = Path(temporary)
        source = scratch / "source"
        source.mkdir()
        if revision:
            archive = git(repo, "archive", "--format=tar", commit)
            subprocess.run(["tar", "-xf", "-"], cwd=source, input=archive, check=True)
            source_hash = hashlib.sha256(archive).hexdigest()
        else:
            source_hash = worktree_snapshot(repo, source)
        inputs = {
            "revision": commit,
            "status": status,
            "kind": "git-archive" if revision else "worktree",
            "sourceHash": source_hash,
            "toolchain": tools,
            "buildCommand": BUILD_COMMAND,
        }
        key = identity(inputs)
        destination = cache / key
        if destination.exists():
            validate(destination)
            return destination, {"reused": True, "buildSeconds": 0.0, "totalSeconds": time.monotonic() - started}

        staged = scratch / "artifact"
        staged.mkdir()
        log = cache / f"{key}.{os.getpid()}.build.log"
        begin = time.monotonic()
        with log.open("wb") as output:
            result = subprocess.run(BUILD_COMMAND, cwd=source, env=build_env, stdout=output, stderr=subprocess.STDOUT)
        elapsed = time.monotonic() - begin
        if result.returncode:
            raise ValueError(f"Renderer build failed, see {log}")
        output = source / "build"
        binary = staged / "asciine-render"
        shutil.copy2(output / binary.name, binary)
        for directory, glob in (("Shaders", "*.metallib"), ("OceanDrive", "*.json")):
            for file in (output / directory).rglob(glob):
                target = staged / file.relative_to(output)
                target.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(file, target)
        probe = subprocess.run(
            [str(binary), "raytrace", "--benchmark-protocol"],
            env=environment(),
            capture_output=True,
            text=True,
            timeout=15,
        )
        if probe.returncode:
            raise ValueError(
                f"{commit[:12]} lacks the supported trial CLI; use an equivalent isolated measurement patch. "
                f"Probe: {probe.stderr.strip()}"
            )
        protocol = json.loads(probe.stdout)
        check_protocol(protocol)
        shutil.copy2(log, staged / "build.log")
        receipt = output / "asciine-render.build.txt"
        if receipt.exists():
            shutil.copy2(receipt, staged / receipt.name)
        write_json(
            staged / "artifact.json",
            {
                "artifactSchema": SCHEMA,
                "cacheKey": key,
                "inputs": inputs,
                "protocol": protocol,
                "files": runtime_manifest(staged),
                "buildSeconds": elapsed,
            },
        )
        try:
            staged.rename(destination)
        except OSError as error:
            if error.errno not in (errno.EEXIST, errno.ENOTEMPTY):
                raise
        validate(destination)
        return destination, {"reused": False, "buildSeconds": elapsed, "totalSeconds": time.monotonic() - started}
