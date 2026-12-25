"""Build the macOS menu app and Swift modules used by the test harness."""

import hashlib
import json
import platform
import subprocess
from pathlib import Path

from runtime import BUILD, ROOT, RUNTIME, prepare, require

SRC = ROOT / "Sources"
FRAMEWORKS = RUNTIME / "Frameworks"
MODULES = (
    "SkyfallLiteRT",
    "SkyfallCore",
    "SkyfallL10n",
    "SkyfallVoice",
    "SkyfallSession",
    "SkyfallOnboarding",
    "SkyfallApp",
)
BRIDGED = {"SkyfallSession", "SkyfallOnboarding", "SkyfallApp"}
TARGET = "arm64-apple-macosx15.5"


def configure():
    require(
        platform.system() == "Darwin" and platform.machine() == "arm64",
        "Use a native Apple silicon macOS environment",
    )
    prepare()
    # Some Command Line Tools include a duplicate Swift module map.
    empty = BUILD / "empty.modulemap"
    empty.write_bytes(b"")
    overlay = {
        "version": 0,
        "roots": [
            {
                "type": "file",
                "name": "/Library/Developer/CommandLineTools/usr/include/swift/module.modulemap",
                "external-contents": str(empty),
            }
        ],
    }
    (BUILD / "overlay.json").write_text(json.dumps(overlay))


def flags(version="5"):
    return [
        "xcrun",
        "swiftc",
        "-swift-version",
        version,
        "-target",
        TARGET,
        "-module-cache-path",
        BUILD / "cache",
        "-vfsoverlay",
        BUILD / "overlay.json",
        "-I",
        SRC / "CSherpaOnnx/include",
        "-I",
        BUILD,
        "-enable-bare-slash-regex",
    ]


def link(rpath):
    return ["-L", FRAMEWORKS, "-lsherpa-onnx-c-api", "-Xlinker", "-rpath", "-Xlinker", rpath]


def modules():
    return [BUILD / f"lib{name}.a" for name in MODULES if name != "SkyfallApp"]


def sources(name):
    files = sorted((SRC / name).rglob("*.swift"))
    if name in {"SkyfallL10n", "SkyfallOnboarding"}:
        resource = BUILD / f"{name}Resources.swift"
        resource.write_text(
            "import Foundation\nextension Bundle { static let module = "
            'Bundle(url: Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/'
            f'skyfall_{name}.bundle"))! }}\n'
        )
        files.append(resource)
    return files


def build():
    configure()
    toolchain = subprocess.check_output(["xcrun", "swiftc", "--version"])
    state = hashlib.sha256(toolchain + Path(__file__).read_bytes())
    libraries = []
    for path in sorted((SRC / "CSherpaOnnx").rglob("*")):
        if path.is_file():
            state.update(path.read_bytes())
    for name in MODULES:
        inputs = sources(name)
        version = "5" if name in BRIDGED else "6"
        args = [*flags(version), "-whole-module-optimization", "-Onone", "-module-name", name, *inputs]
        if name == "SkyfallApp":
            target = BUILD / "Skyfall"
            args += [*libraries, *link("@executable_path/../Frameworks")]
            outputs = [target]
        else:
            target = BUILD / f"lib{name}.a"
            swiftmodule = BUILD / f"{name}.swiftmodule"
            args += [
                "-emit-module",
                "-emit-module-path",
                swiftmodule,
                "-emit-library",
                "-static",
                "-enable-testing",
            ]
            outputs = [target, swiftmodule]
            libraries.append(target)
        args += ["-o", target]
        state.update(repr(args).encode())
        for file in inputs:
            state.update(file.read_bytes())
        stamp = BUILD / f"{name}.stamp"
        if not (
            all(x.is_file() for x in outputs)
            and stamp.exists()
            and stamp.read_text() == state.hexdigest()
        ):
            print("Compiling", name, flush=True)
            stamp.unlink(missing_ok=True)
            subprocess.run(args, check=True)
            stamp.write_text(state.hexdigest())


if __name__ == "__main__":
    build()
