"""Checksum-pinned Sparkle binaries for the official release target only."""

import base64
import os
import subprocess
import tarfile
import tempfile
from pathlib import Path

from runtime import BUILD, fetch, require

VERSION = "2.11.1"
ARCHIVE = f"Sparkle-{VERSION}.tar.xz"
DIGEST = "d1ab0b72bb04127d1bc3c530a65521a69399149c772d18937e4b5a18a73ade98"
ROOT = BUILD / "sparkle-tools"
FRAMEWORK = ROOT / "Sparkle.framework"
ACCOUNT = "skyfall-updates-v1"
PUBLIC_KEY = "yusCvx5ErD1M6xlSIkI4MK31V5s/HW063eUrbSEGaaQ="
REPOSITORY = "https://github.com/Air-crypto/skyfall"
FEED = REPOSITORY + "/releases/latest/download/appcast.xml"


def prepare():
    """Check the actual extracted framework and tools, even on a cached build."""
    require(not BUILD.is_symlink() and not ROOT.is_symlink(), "Unexpected build link")
    archive = BUILD / ARCHIVE
    fetch(f"https://github.com/sparkle-project/Sparkle/releases/download/{VERSION}/{ARCHIVE}",
          archive, DIGEST, 16369916)
    if not ROOT.exists():
        with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
            stage = Path(tmp) / "sparkle"
            stage.mkdir()
            subprocess.run(["/usr/bin/tar", "-xf", archive, "-C", stage], check=True)
            stage.rename(ROOT)
    expected = set()
    with tarfile.open(archive) as tar:
        for member in tar:
            relative = Path(member.name)
            if relative.parts[0] not in {"Sparkle.framework", "bin", "LICENSE"} or member.isdir():
                continue
            file = ROOT / relative
            require(file.resolve().is_relative_to(ROOT) and file.parent.resolve() == file.parent,
                    "Unexpected path in updater distribution")
            if member.issym():
                require(file.is_symlink() and os.readlink(file) == member.linkname, "Unexpected framework link")
            else:
                require(member.isfile() and file.is_file() and not file.is_symlink()
                        and file.read_bytes() == tar.extractfile(member).read(), "Modified Sparkle file")
            expected.add(file)
    require({f for f in FRAMEWORK.rglob("*") if f.is_symlink() or not f.is_dir()} <= expected,
            "Extra file in Sparkle framework")
    require(len(base64.b64decode(PUBLIC_KEY, validate=True)) == 32, "Missing Sparkle public key")
    subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", FRAMEWORK], check=True)


def options():
    return {
        "SUFeedURL": FEED,
        "SUPublicEDKey": PUBLIC_KEY,
        "SUEnableAutomaticChecks": True,
        "SUAutomaticallyUpdate": True,
        "SUScheduledCheckInterval": 86400,
        "SUVerifyUpdateBeforeExtraction": True,
        "SURequireSignedFeed": True,
        "SUSignedFeedFailureExpirationInterval": 0,
        "SURequireFeedBundleIdentifier": True,
        "SUAllowsKeyRotationBeforeExtraction": False,
        "SUSendsSystemProfile": False,
    }


if __name__ == "__main__":
    prepare()
