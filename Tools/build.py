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
        "-file-prefix-map", f"{ROOT}=.",
        "-debug-prefix-map", f"{ROOT}=.",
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


def build(release=False):
    configure()
    if release:
        import sparkle
        sparkle.prepare()
    toolchain = subprocess.check_output(["xcrun", "swiftc", "--version"])
    state = hashlib.sha256(toolchain + Path(__file__).read_bytes())
    libraries = []
    for path in sorted((SRC / "CSherpaOnnx").rglob("*")):
        if path.is_file():
            state.update(path.read_bytes())
    for name in MODULES:
        inputs = sources(name)
        version = "5" if name in BRIDGED else "6"
        # Absolute Swift input paths can survive in the executable via #filePath,
        # including in builds using prefix maps. Compile from the checkout root.
        paths = [path.relative_to(ROOT) for path in inputs]
        # Audio history, transcript reconciliation and speaker checks run
        # for every progress snapshot. Exercise the same optimized code
        # in the regression suite and the app.
        # The model installer streams and transposes large tensors once.
        optimized = name in {"SkyfallVoice", "SkyfallSession", "SkyfallCore", "SkyfallOnboarding"}
        # The release renders the changing point cloud on the app's frame clock.
        level = "-O" if optimized or (release and name == "SkyfallApp") else "-Onone"
        args = [*flags(version), "-whole-module-optimization", level, "-module-name", name, *paths]
        if name == "SkyfallApp":
            if release:
                args += ["-D", "SKYFALL_RELEASE", "-F", sparkle.ROOT, "-framework", "Sparkle"]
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
            subprocess.run(args, check=True, cwd=ROOT)
            stamp.write_text(state.hexdigest())


if __name__ == "__main__":
    build()
