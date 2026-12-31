"""Rebuild geographic data from Natural Earth's public domain GeoJSON.

Run with the geojson directory of github.com/nvkelso/natural-earth-vector
as the only argument. No network or generator is used at build or runtime.
"""
import base64
import bisect
import json
import math
import sys
import textwrap
import unicodedata
from collections import defaultdict
from pathlib import Path

root = Path(__file__).resolve().parents[1]
source = Path(sys.argv[1])


def features(name):
    return json.loads((source / f"ne_{name}.geojson").read_text())["features"]


def coastline():
    polygons = [f["geometry"]["coordinates"] for f in features("110m_land")]
    rows = 128
    bits = []
    for j in range(rows):
        y = 90 - (j + 0.5) * 180 / rows
        xs = []
        for polygon in polygons:
            for ring in polygon:
                for (a, b), (c, d) in zip(ring, ring[1:]):
                    if (b > y) != (d > y):
                        xs.append(a + (c - a) * (y - b) / (d - b))
        xs.sort()
        n = max(1, round(2 * rows * math.cos(math.radians(y))))
        for i in range(n):
            bits.append(bisect.bisect(xs, 360 * (i + (j % 2) * 0.5) / n - 180) % 2)
    mask = bytearray((len(bits) + 7) // 8)
    for i, b in enumerate(bits):
        mask[i >> 3] |= b << (i % 8)
    path = root / "Sources/SkyfallApp/VisualLand.swift"
    header, _, footer = path.read_text().split('"""')
    lines = textwrap.wrap(base64.b64encode(mask).decode(), 98)
    path.write_text(header + '"""\n' + "\n".join(lines) + '\n"""' + footer)


def places():
    # Omit ambiguous unqualified names. The OS time zone data can still
    # disambiguate cities like London and Paris by their canonical zone.
    def key(name):
        value = unicodedata.normalize("NFKD", name).encode("ascii", "ignore").decode().lower()
        return " ".join("".join(c if c.isalpha() else " " for c in value).split())

    groups = defaultdict(list)
    for f in features("10m_populated_places_simple"):
        p = f["properties"]
        name = p["name"]
        country = p["adm0name"].replace("United States of America", "United States")
        lat, lon = p["latitude"], p["longitude"]
        record = f"{name}\t{country}\t{lat:.4f}\t{lon:.4f}"
        if key(name):
            groups[key(name)].append((p["adm1name"] or country, record))
    entries = {}
    for query, matches in groups.items():
        if len(matches) == 1:
            entries[query] = matches[0][1]
        else:
            for state, record in matches:
                full = query + " " + key(state)
                entries[full] = record if full not in entries else None
    lines = [f"{k}\t{v}\n" for k, v in sorted(entries.items()) if v]
    (root / "config/visual-cities.tsv").write_text("".join(lines))


coastline()
places()
