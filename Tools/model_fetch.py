"""Download the optional reader weights at a pinned revision. No model is executed."""

import argparse
import concurrent.futures
import os
import shutil
import subprocess
import tempfile
import time
from pathlib import Path

from runtime import BUILD, require, verify_file

URL = (
    "https://huggingface.co/ggml-org/Qwen3.5-4B-GGUF/resolve/8d43d974efc48399cb58957ad49c8b26bf5a109c/"
)
FILE = "Qwen3.5-4B-Q4_K_M.gguf"
SIZE = 3032091584
SHA = "217002fa8008ef4fc6d548353a3aebef055a96e6ff8e0e2c0953ef8254a89c14"
STEP = 64 * 1024 * 1024


def check(path):
    verify_file(path, SHA)
    require(path.stat().st_size == SIZE, "Unexpected reader model size")


def download(dest):
    os.umask(0o077)
    require(dest.resolve() == dest, "Use a destination without symbolic links")
    dest.mkdir(exist_ok=True, parents=True)
    target = dest / FILE
    if os.path.lexists(target):
        check(target)
        print("Existing weights verified.")
        return
    work = dest / "qwen35-weight-chunks"
    work.mkdir(mode=0o700, exist_ok=True)
    require(not work.is_symlink() and work.stat().st_uid == os.getuid(), "Unexpected download folder")

    def part(index):
        first = index * STEP
        end = min(SIZE, first + STEP)
        name = work / str(index)
        for retry in range(5):
            if os.path.lexists(name):
                require(
                    not name.is_symlink() and name.is_file() and name.stat().st_nlink == 1,
                    "Unexpected partial download",
                )
            done = name.stat().st_size if name.exists() else 0
            if done == end - first:
                return name
            require(0 <= done < end - first, "Invalid partial length")
            with name.open("ab") as out:
                subprocess.run(
                    [
                        "/usr/bin/curl",
                        "-q",
                        "-fsSL",
                        "--proto",
                        "=https",
                        "--proto-redir",
                        "=https",
                        "--connect-timeout",
                        "18",
                        "--max-time",
                        "240",
                        "--speed-time",
                        "45",
                        "--speed-limit",
                        "30000",
                        "--max-filesize",
                        str(end - first - done),
                        "--range",
                        f"{first + done}-{end - 1}",
                        URL + FILE,
                    ],
                    stdout=out,
                    check=False,
                )
            if name.stat().st_size == end - first:
                print("Received chunk", index + 1, flush=True)
                return name
            time.sleep(2 + retry)
        raise RuntimeError(f"Incomplete download at chunk {index + 1}")

    with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
        names = list(pool.map(part, range((SIZE + STEP - 1) // STEP)))
    with tempfile.TemporaryDirectory(dir=dest) as temp:
        assembled = Path(temp) / FILE
        with assembled.open("xb") as out:
            for name in names:
                with name.open("rb") as stream:
                    shutil.copyfileobj(stream, out, 4 * 1024 * 1024)
        check(assembled)
        os.link(assembled, target)
    for name in names:
        name.unlink()
    work.rmdir()
    print("Verified", target.name, SHA)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("destination", type=Path, nargs="?", default=BUILD / "weights")
    download(parser.parse_args().destination.absolute())
