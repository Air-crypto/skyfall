"""Build the optional text worker using local Apple silicon Homebrew libraries."""

import os
import re
import shutil
import subprocess
import tempfile
from pathlib import Path

from runtime import BUILD, ROOT, require

READER = BUILD / "Reader"
LIBS = (
    "libllama.0.dylib",
    "libggml.0.dylib",
    "libggml-base.0.dylib",
    "libggml-local-cpu.so",
    "libggml-metal.so",
    "libggml-blas.so",
    "libomp.dylib",
)
LICENSES = ("ggml-license.txt", "llama.cpp-license.txt", "libomp-license.txt")
APPLE = ("/System/", "/usr/lib/")


def output(*args):
    return subprocess.check_output(args, text=True).strip()


def run(*args):
    subprocess.run(args, check=True)


def deps(file):
    return [
        line.strip().split(" (compatibility")[0]
        for line in output("/usr/bin/otool", "-L", file).splitlines()[1:]
    ]


def verify(folder):
    require(not folder.is_symlink(), "Unexpected reader link")
    files = set(LIBS + ("LocalReader",))
    require({p.name for p in folder.iterdir()} == files | set(LICENSES), "Unexpected worker payload")
    for path in folder.iterdir():
        require(path.is_file() and not path.is_symlink(), "Invalid worker file")
        if path.name in files:
            run("/usr/bin/codesign", "--verify", "--strict", path)
            for dep in deps(path):
                require(
                    dep.startswith(APPLE)
                    or (dep == "@loader_path/" + Path(dep).name and Path(dep).name in LIBS),
                    f"Unbundled worker dependency: {dep}",
                )


def cpu_plugin(ggml):
    # Select the matching Homebrew implementation at build time.
    chip = output("/usr/sbin/sysctl", "-n", "machdep.cpu.brand_string")
    match = re.search(r"\bM(\d+)\b", chip)
    generation = int(match[1]) if match else 1
    choices = [f"m{generation}"]
    if generation >= 4:
        choices.append("m4")
    if generation >= 2:
        choices.append("m2_m3")
    for arch in choices + ["m1"]:
        file = ggml / "libexec" / f"libggml-cpu-apple_{arch}.so"
        if file.is_file():
            return file
    raise RuntimeError("Missing ggml CPU plugin. See the reader requirements in the README.")


def build_reader(portable=False):
    require(not BUILD.is_symlink() and not READER.is_symlink(), "Unexpected build link")
    BUILD.mkdir(exist_ok=True)
    brew = Path(output("brew", "--prefix")) / "opt"
    ggml, llama, omp = (brew / pkg for pkg in ("ggml", "llama.cpp", "libomp"))
    inputs = (
        llama / "lib" / LIBS[0],
        ggml / "lib" / LIBS[1],
        ggml / "lib" / LIBS[2],
        # A release is shared across Apple silicon generations. Use the baseline CPU plugin.
        ggml / "libexec/libggml-cpu-apple_m1.so" if portable else cpu_plugin(ggml),
        ggml / "libexec" / LIBS[4],
        ggml / "libexec" / LIBS[5],
        omp / "lib" / LIBS[6],
    )
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        out = Path(tmp) / "worker"
        out.mkdir()
        for name, origin in zip(LIBS, inputs):
            shutil.copyfile(origin, out / name)
            (out / name).chmod(0o755)
        for name, origin in zip(LICENSES, (ggml / "LICENSE", llama / "LICENSE", omp / "LICENSE.TXT")):
            shutil.copyfile(origin, out / name)
        exe = out / "LocalReader"
        run(
            "/usr/bin/clang++",
            "-O2",
            f"-ffile-prefix-map={ROOT}=.",
            "-std=c++17",
            "-arch",
            "arm64",
            "-mmacosx-version-min=15.5",
            "-I",
            llama / "include",
            "-I",
            ggml / "include",
            ROOT / "Sources/Reader/local_reader.cpp",
            "-L",
            llama / "lib",
            "-L",
            ggml / "lib",
            "-lllama",
            "-lggml",
            "-lggml-base",
            "-Wl,-headerpad_max_install_names",
            "-o",
            exe,
        )
        for file in [out / name for name in LIBS] + [exe]:
            ops = ["-id", "@loader_path/" + file.name] if file.suffix == ".dylib" else []
            for dep in deps(file):
                name = Path(dep).name
                if dep.startswith(APPLE) or name == file.name:
                    continue
                require(name in LIBS, f"Review new library dependency: {dep}")
                ops += ["-change", dep, "@loader_path/" + name]
            if ops:
                run("/usr/bin/install_name_tool", *ops, file)
            run("/usr/bin/codesign", "--force", "--timestamp=none", "-s", "-", file)
        verify(out)
        if READER.exists():
            require((READER / "LocalReader").is_file(), "Unexpected existing reader directory")
            shutil.rmtree(READER)
        out.rename(READER)
    print("Verified the local reader and its bundled libraries.")


if __name__ == "__main__":
    os.environ["HOMEBREW_NO_AUTO_UPDATE"] = "1"
    build_reader()
