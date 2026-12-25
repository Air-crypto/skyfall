"""Fetch the pinned ERes2Net speaker model and optional public test audio."""

import argparse
import json
from pathlib import Path

from runtime import BUILD, ROOT, fetch, require

SPEAKERS = "https://github.com/k2-fsa/sherpa-onnx/releases/download/speaker-recongition-models/"


def speaker_assets(tests=False):
    require(not BUILD.is_symlink(), "Refusing a linked build directory")
    assets = json.loads((ROOT / "config/assets.json").read_text())
    for name, expected in assets.items():
        require(Path(name).name == name, "Unexpected asset path")
        if name.endswith(".wav"):
            if not tests:
                continue
            destination = BUILD / "clips" / name
        else:
            require(name.endswith(".onnx"), "Unexpected speaker model")
            destination = BUILD / "speaker.onnx"
        fetch(SPEAKERS + name, destination, expected, 128 * 1024 * 1024)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--tests", action="store_true", help="Include public speaker comparison clips")
    speaker_assets(parser.parse_args().tests)
