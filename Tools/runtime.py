"""Verify the pinned upstream runtime. Never launch or copy its main program."""

import hashlib
import json
import os
import shutil
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / ".build"
RUNTIME = BUILD / "runtime"
DMG = "Skyfall-0.3.1.dmg"
URL = "https://github.com/PycKamil/skyfall/releases/download/v0.3.1/" + DMG
DIGEST = "5c70bebb049767918d07a9327dd19b687f6e2b28b49731ad503b0490ebd09cbb"
EXECUTABLE = "fcf003d614ed8b22ee5dc04215353b84e5382e6122117b1676debea4625308ac"
REQUIREMENT = (
    '=identifier "io.github.pyckamil.skyfall" and anchor apple generic '
    'and certificate leaf[subject.OU] = "8BX56LAZ8B"'
)


def digest(path):
    h = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


def verify_file(path, expected):
    require(
        path.is_file() and not path.is_symlink() and digest(path) == expected,
        f"Missing or unexpected file: {path.name}",
    )


def fetch(url, dest, expected, limit):
    dest.parent.mkdir(parents=True, exist_ok=True)
    if not os.path.lexists(dest):
        with tempfile.TemporaryDirectory(dir=dest.parent) as tmp:
            part = Path(tmp) / "asset"
            subprocess.run(
                [
                    "/usr/bin/curl",
                    "-q",
                    "--proto",
                    "=https",
                    "--proto-redir",
                    "=https",
                    "-fsSL",
                    "--retry",
                    "2",
                    "--connect-timeout",
                    "20",
                    "--max-time",
                    "300",
                    "--max-filesize",
                    str(limit),
                    "-o",
                    part,
                    url,
                ],
                check=True,
            )
            verify_file(part, expected)
            os.link(part, dest)
        print("Verified", dest.name, flush=True)
    verify_file(dest, expected)


def manifest():
    records = json.loads((ROOT / "config/runtime-files.json").read_text())
    pins = {entry["path"]: entry["sha256"] for entry in records}
    require(pins and len(pins) == len(records), "Missing or duplicate runtime entries")
    for key in pins:
        path = Path(key)
        require(
            path.parts[0] in ("Frameworks", "Resources") and ".." not in path.parts,
            "Invalid runtime path",
        )
    return pins


def verify(runtime=RUNTIME):
    require(runtime.is_dir() and not runtime.is_symlink(), "Invalid runtime folder")
    pins = manifest()
    files = set()
    for path in runtime.rglob("*"):
        require(not path.is_symlink(), "Unexpected runtime link")
        if path.is_dir():
            continue
        name = path.relative_to(runtime).as_posix()
        require(name in pins, f"Unexpected runtime file: {name}")
        verify_file(path, pins[name])
        files.add(name)
    require(files == set(pins), "Runtime is incomplete. Clear the build folder and retry.")
    verify_file(ROOT / "config/models.lock", pins["Resources/models.lock"])


def prepare():
    require(not BUILD.is_symlink(), "Refusing a linked build directory")
    BUILD.mkdir(exist_ok=True)
    if os.path.lexists(RUNTIME):
        verify()
        return
    if "SKYFALL_DMG" in os.environ:
        image = Path(os.environ["SKYFALL_DMG"]).expanduser().absolute()
        verify_file(image, DIGEST)
    else:
        image = BUILD / DMG
        fetch(URL, image, DIGEST, 33355989)
    # Keep the volume separate from the staging tree. Never recursively remove
    # the mount point if ejection fails.
    mount = Path(tempfile.mkdtemp(prefix="volume-", dir=BUILD))
    subprocess.run(
        [
            "/usr/sbin/diskutil",
            "image",
            "attach",
            "--readOnly",
            "--nobrowse",
            "--mountPoint",
            mount,
            image,
        ],
        check=True,
        stdout=subprocess.DEVNULL,
    )
    try:
        app = mount / "Skyfall.app"
        subprocess.run(
            ["/usr/bin/codesign", "--verify", "--deep", "--strict", "-R", REQUIREMENT, app], check=True
        )
        contents = app / "Contents"
        verify_file(contents / "MacOS/Skyfall", EXECUTABLE)
        with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
            stage = Path(tmp) / "runtime"
            for name, expected in manifest().items():
                origin = contents / name
                verify_file(origin, expected)
                dest = stage / name
                dest.parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(origin, dest)
                if name.startswith("Frameworks/"):
                    dest.chmod(0o755)
            verify(stage)
            stage.rename(RUNTIME)
    finally:
        subprocess.run(["/usr/sbin/diskutil", "eject", mount], check=True, stdout=subprocess.DEVNULL)
        if mount.exists():
            mount.rmdir()
    print("Verified upstream signature and pinned resources.", flush=True)


if __name__ == "__main__":
    prepare()
