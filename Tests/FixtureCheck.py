"""Verify the fictional files and test the browser exercise on loopback."""

import hashlib
import http.client
import json
import re
import subprocess
import sys
from pathlib import Path
from urllib.parse import urlsplit

ROOT = Path(__file__).resolve().parents[1]
FIXTURES = ROOT / "Fixtures"


def check(ok, message):
    if not ok:
        raise ValueError(message)


def validate():
    total = 0
    for manifest in sorted(FIXTURES.glob("*.sha.json")):
        folder = FIXTURES / manifest.name.removesuffix(".sha.json")
        files = set()
        for entry in json.loads(manifest.read_bytes()):
            name = entry["path"]
            path = folder / name
            check(name == Path(name).name and name not in files, f"Unexpected name in {manifest}")
            check(path.is_file() and not path.is_symlink(), f"Missing fixture {name}")
            check(hashlib.sha256(path.read_bytes()).hexdigest() == entry["sha256"], f"Changed {name}")
            files.add(name)
        expected = {f.name for f in folder.iterdir() if not f.name.startswith(".")}
        check(files == expected, f"Incomplete manifest {manifest.name}")
        total += len(files)
    check(total > 0, "No manifests found")
    print(f"Verified {total} files in the fixture manifests.")


def browser(group):
    server = subprocess.Popen(
        [sys.executable, "-B", ROOT / "Examples/LocalPages.py", group],
        stdout=subprocess.PIPE,
        text=True,
    )
    try:
        url = urlsplit(server.stdout.readline().strip().split(" ")[-1])
        check(
            url.hostname == "127.0.0.1"
            and url.port is not None
            and re.fullmatch(r"/[a-f0-9]{24}/Index\.html", url.path),
            "Invalid local address",
        )
        base = url.path.rsplit("/", 1)[0] + "/"

        def get(path, host=None):
            client = http.client.HTTPConnection("127.0.0.1", url.port, timeout=3)
            try:
                client.request("GET", path, headers={"Host": host} if host else {})
                response = client.getresponse()
                return response.status, response.headers, response.read()
            finally:
                client.close()

        for page in sorted((FIXTURES / group).glob("*.html")):
            code, headers, body = get(base + page.name)
            check(code == 200 and body == page.read_bytes(), f"Page mismatch: {page.name}")
            policy = headers["Content-Security-Policy"]
            check(
                "default-src 'none'" in policy and "form-action 'none'" in policy,
                f"Incomplete content policy: {page.name}",
            )
        for path in ("/", "/Index.html", base, base + "../Index.html", base + "Index.html?query"):
            check(get(path)[0] == 404, "Unexpected path served")
        check(get(url.path, "example.org")[0] == 404, "Unexpected host accepted")
        print(f"Verified local pages and access limits for {group}.")
    finally:
        server.terminate()
        server.wait(timeout=5)


if __name__ == "__main__":
    validate()
    for name in ("Atlas", "Elm", "Grove", "Portal"):
        browser(name)
