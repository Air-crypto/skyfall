"""Exercise AppKit with synthetic state. No screen capture, speech, or live controls."""

import os
import plistlib
import shutil
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parents[1] / "Tools"))
from build import BUILD, FRAMEWORKS, SRC, build, flags, link, modules
from runtime import RUNTIME, require


def main():
    build()
    art = BUILD / "previews"
    require(not art.is_symlink(), "Unexpected preview directory")
    app = art / "Preview.app/Contents"
    resources = app / "Resources"
    exe = app / "MacOS/OrbPreview"
    for folder in (resources, exe.parent):
        folder.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(HERE.parents[1] / "config/visual-cities.tsv", resources / "visual-cities.tsv")
    for component in ["L10n", "Onboarding"]:
        bundle = f"skyfall_Skyfall{component}.bundle"
        shutil.copytree(RUNTIME / "Resources" / bundle, resources / bundle, dirs_exist_ok=True)
    info = {
        "CFBundleIdentifier": "local.skyfall.interface.tests",
        "CFBundleExecutable": exe.name,
        "CFBundleName": "OrbPreview",
        "LSBackgroundOnly": True,
        "CFBundleVersion": "1",
    }
    (app / "Info.plist").write_bytes(plistlib.dumps(info))
    files = [f for f in sorted((SRC / "SkyfallApp").glob("*.swift")) if f.name != "main.swift"]
    files.extend(sorted(HERE.glob("*.swift")))
    libs = modules()
    args = [
        *flags(),
        "-D",
        "SKYFALL_TEST_POWER",
        "-parse-as-library",
        "-module-name",
        "SkyfallApp",
        "-whole-module-optimization",
        "-Onone",
        *files,
        *libs,
        *link(FRAMEWORKS),
        "-o",
        exe,
    ]
    if not exe.exists() or any(
        x.stat().st_mtime > exe.stat().st_mtime for x in files + libs + [Path(__file__)]
    ):
        subprocess.run(args, check=True, timeout=420)
    subprocess.run(
        [exe, *sys.argv[1:]],
        cwd=art,
        check=True,
        timeout=420,
        env={**os.environ, "SWIFT_BACKTRACE": "disable"},
    )


if __name__ == "__main__":
    main()
