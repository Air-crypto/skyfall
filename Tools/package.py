"""Assemble a locally signed .build/Skyfall.app without any fixture interface."""

import argparse
import os
import plistlib
import re
import shutil
import subprocess
import tempfile
from pathlib import Path

import sparkle
from visual_worker import build_worker
from build import build
from build_reader import LIBS, LICENSES, READER, build_reader
from build_reader import verify as verify_reader
from fetch import speaker_assets
from runtime import BUILD, ROOT, RUNTIME, digest, manifest, require, verify_file

# Keep the identifier compatible with existing local permissions and preferences.
IDENTIFIER = "local.skyfall.personal.v2"
APP = BUILD / "Skyfall.app"


VERSION = "0.4.5"
# Intermediate local builds share the public update channel. Use a higher
# build number for the next release so they can receive it as well.
BUILD_NUMBER = 106


def metadata():
    return {
        "CFBundleDevelopmentRegion": "en",
        "CFBundleDisplayName": "Skyfall",
        "CFBundleExecutable": "Skyfall",
        "CFBundleIconFile": "AppIcon",
        "CFBundleIdentifier": IDENTIFIER,
        "CFBundleInfoDictionaryVersion": "6.0",
        "CFBundleLocalizations": ["en", "zh-Hans"],
        "CFBundleName": "Skyfall",
        "CFBundlePackageType": "APPL",
        "CFBundleShortVersionString": VERSION,
        "CFBundleVersion": str(BUILD_NUMBER),
        # Ask the allocator to return unused pages after the voice stack stops.
        "LSEnvironment": {"MallocSpaceEfficient": "1"},
        "LSMinimumSystemVersion": "27.0",
        "LSUIElement": True,
        "NSHighResolutionCapable": True,
        "NSHumanReadableCopyright": "Copyright © 2026 Kamil Pyć and Skyfall contributors",
        "NSMicrophoneUsageDescription": "Skyfall processes spoken requests on this Mac.",
        "NSScreenCaptureUsageDescription": "Skyfall reads the target window and shows a local thumbnail.",
        "NSSpeechRecognitionUsageDescription": "Skyfall transcribes spoken requests on this Mac.",
        "SkyfallBuildConfiguration": "release",
    }


def sign(app, identity):
    codesign = "/usr/bin/codesign"
    result = subprocess.run(
        [codesign, "--force", "--timestamp=none", "--sign", identity, app],
        capture_output=True,
        check=False,
        text=True,
    )
    require(result.returncode == 0, result.stderr.replace(identity, "<identity>"))
    subprocess.run([codesign, "--verify", "--deep", "--strict", app], check=True)
    if identity != "-":
        rule = f'=identifier "{IDENTIFIER}" and certificate leaf = H"{identity}"'
        result = subprocess.run(
            [codesign, "--verify", "--strict", "-R", rule, app], capture_output=True, check=False
        )
        require(result.returncode == 0, "Unexpected signing identity")


def package(reader, identity, release=False):
    if release:
        require(identity != "-", "Official updates require a stable signing certificate.")
    require(
        identity == "-" or re.fullmatch("[a-fA-F0-9]{40}", identity),
        "Use SIGNING_IDENTITY with a local certificate SHA-1 or '-' for an ad hoc build.",
    )
    build(release=release)
    if not release:
        speaker_assets()
    if reader:
        build_reader(portable=release)
        verify_reader(READER)
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        stage = Path(tmp) / APP.name
        contents = stage / "Contents"
        (contents / "MacOS").mkdir(parents=True)
        shutil.copy2(BUILD / "Skyfall", contents / "MacOS/Skyfall")
        for name in ("Frameworks", "Resources"):
            shutil.copytree(RUNTIME / name, contents / name)
        for name, checksum in manifest().items():
            verify_file(contents / name, checksum)
        resources = contents / "Resources"
        shutil.copyfile(ROOT / "config/visual-cities.tsv", resources / "visual-cities.tsv")
        shutil.copyfile(ROOT / "config/visual-pack.json", resources / "visual-pack.json")
        info = metadata()
        if release:
            # Onboarding installs the speaker model alongside Parakeet. No
            # biometric model, enrollment or test audio goes in a release.
            with (resources / "models.lock").open("ab") as output:
                output.write(b"\n\n" + (ROOT / "config/speaker.lock").read_bytes())
            shutil.copytree(sparkle.FRAMEWORK, contents / "Frameworks/Sparkle.framework", symlinks=True)
            shutil.copyfile(sparkle.ROOT / "LICENSE", resources / "Sparkle-LICENSE.txt")
            info.update(sparkle.options())
        else:
            shutil.copyfile(BUILD / "speaker.onnx", resources / "speaker.onnx")
        for notice in ("onnx-license.txt", "sherpa-license.txt", "litert-license.txt"):
            shutil.copyfile(ROOT / "licenses" / notice, resources / notice)
        shutil.copyfile(ROOT / "LICENSE", resources / "LICENSE.txt")
        shutil.copyfile(ROOT / "THIRD_PARTY_NOTICES.md", resources / "THIRD_PARTY_NOTICES.md")
        shutil.copyfile(ROOT / "licenses/Speaker-model.txt", resources / "Speaker-model.txt")
        if reader:
            for name in LIBS + ("LocalReader",):
                shutil.copy2(READER / name, contents / "Frameworks" / name)
            for name in LICENSES:
                shutil.copyfile(READER / name, resources / name)
            shutil.copyfile(ROOT / "licenses/Reader-model.txt", resources / "Reader-model.txt")
        (contents / "Info.plist").write_bytes(plistlib.dumps(info))
        (contents / "PkgInfo").write_bytes(b"APPL????")
        build_worker(contents, identity)
        sign(stage, identity)
        require(not APP.is_symlink(), "Unexpected destination link")
        if APP.exists():
            require((APP / "Contents/MacOS/Skyfall").is_file(), "Unexpected package directory")
            old = plistlib.loads((APP / "Contents/Info.plist").read_bytes())
            require(old.get("CFBundleIdentifier") == IDENTIFIER, "Unrecognized existing app")
            shutil.rmtree(APP)
        stage.rename(APP)
    print(
        "Verified .build/Skyfall.app", "with local reader" if reader else "without the optional reader"
    )
    print("Executable SHA-256", digest(APP / "Contents/MacOS/Skyfall"))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--reader", action="store_true", help="Build and include the optional text worker"
    )
    parser.add_argument("--release", action="store_true", help="Embed the signed GitHub update channel")
    options = parser.parse_args()
    package(options.reader or options.release, os.environ.get("SIGNING_IDENTITY", "-"), options.release)
