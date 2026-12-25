"""Install verified reader weights in the local support folder. Never replace a model."""

import argparse
import os
import shutil
import tempfile
from pathlib import Path

from model_fetch import FILE, check
from runtime import BUILD, require


def install(source):
    check(source)
    os.umask(0o077)
    base = Path.home() / "Library/Application Support/Skyfall Personal"
    dest = base / "models"
    for folder in (base, dest):
        require(folder == folder.resolve(), "Unexpected support folder link")
        folder.mkdir(mode=0o700, exist_ok=True)
        require(
            folder.is_dir() and folder.stat().st_uid == os.getuid(), "Unexpected support folder owner"
        )
    target = dest / FILE
    if not os.path.lexists(target):
        with tempfile.TemporaryDirectory(dir=dest) as stage:
            temp = Path(stage) / FILE
            shutil.copyfile(source, temp)
            temp.chmod(0o600)
            check(temp)
            os.link(temp, target)
    check(target)
    print("Installed and verified", target.name)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source_dir", type=Path, nargs="?", default=BUILD / "weights")
    install(parser.parse_args().source_dir.absolute() / FILE)
