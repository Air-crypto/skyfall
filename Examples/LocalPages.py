"""Offer only hash-checked local practice pages. Stop with Control-C."""

import hashlib
import http.server
import json
import re
import secrets
import sys
from pathlib import Path


def files(live, group):
    directory = live / group
    if directory.is_symlink() or not directory.is_dir():
        raise ValueError(group)
    urls = {}
    manifest = json.loads((live / (group + ".sha.json")).read_text())
    for entry in manifest:
        name, expected = entry["path"], entry["sha256"]
        if name in urls:
            raise ValueError("Duplicate page")
        if not re.fullmatch("[A-Za-z]{2,28}[.]html", name):
            raise ValueError(name)
        doc = directory / name
        if doc.is_symlink() or not doc.is_file():
            raise ValueError(name)
        raw = doc.read_bytes()
        if hashlib.sha256(raw).hexdigest() != expected:
            raise ValueError(name)
        urls[name] = raw
    return urls


def serve(live, group, marker=None):
    key = secrets.token_hex(12)
    paths = {"/" + key + "/" + name: data for name, data in files(live, group).items()}

    class H(http.server.BaseHTTPRequestHandler):
        def log_message(*args):
            pass

        def do_GET(self):
            if self.path not in paths or self.headers.get("Host") != host:
                self.send_error(404)
                return
            raw = paths[self.path]
            self.send_response(200)
            self.send_header("Content-Type", "text/html;charset=utf-8")
            self.send_header(
                "Content-Security-Policy",
                "default-src 'none'; style-src 'unsafe-inline'; frame-ancestors 'none'; form-action 'none'; base-uri 'none'",
            )
            self.send_header("Cache-Control", "no-store, max-age=0")
            self.send_header("X-Content-Type-Options", "nosniff")
            self.send_header("Referrer-Policy", "no-referrer")
            self.send_header("Content-Length", str(len(raw)))
            self.end_headers()
            self.wfile.write(raw)

    with http.server.ThreadingHTTPServer(("127.0.0.1", 0), H) as server:
        host = "127.0.0.1:" + str(server.server_port)
        base = "http://" + host + "/" + key + "/"
        if marker is not None:
            with marker.open("x") as f:
                f.write(base)
        print("On this Mac only. Open " + base + "Index.html", flush=True)
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            pass
        finally:
            if (
                marker is not None
                and marker.is_file()
                and not marker.is_symlink()
                and marker.read_text() == base
            ):
                marker.unlink()


if __name__ == "__main__":
    group = sys.argv[1] if len(sys.argv) == 2 else "Portal"
    if group not in ("Portal", "Atlas", "Elm", "Grove"):
        raise ValueError("Unknown exercise")
    serve(Path(__file__).resolve().parents[1] / "Fixtures", group)
