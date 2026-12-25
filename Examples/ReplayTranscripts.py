"""Replay five planner workflows on generated tables and documents. No desktop events."""

import csv
import hashlib
import io
import json
import os
import random
import re
import subprocess as sp
import sys
import tempfile
from pathlib import Path

kit = Path(__file__).resolve().parents[1]
plans = kit / "Fixtures/variation.json"
os.umask(0o077)


def hm(t):
    return f"{(t // 60) % 12 or 12}:{t % 60:02} " + ("AM" if t < 720 else "PM")


def build(i):
    ex = {}
    fs = {}

    def grid(n, header, rows):
        rng.shuffle(rows)
        fs[n] = header + "\n" + "".join(",".join(map(str, r)) + "\n" for r in rows)

    x = rng.sample(
        [
            "Mara",
            "Ron",
            "James",
            "Kei",
            "Sheryl",
            "Philip",
            "Toby",
            "Drew",
            "Teresa",
            "Pat",
            "Bryn",
            "Gideon",
            "Ellen",
            "Ann",
            "Regina",
            "Wanda",
        ],
        4,
    )
    y = rng.sample(
        [
            "Lee",
            "Thompson",
            "Muskie",
            "Baker",
            "Martinez",
            "Chen",
            "Pierce",
            "Ingram",
            "Ray",
            "Khan",
            "Hawkins",
            "Jones",
        ],
        4,
    )
    names = [a + " " + b for a, b in zip(x, y)]
    grid(
        "Stewards.csv",
        "Booth,Volunteer,Area",
        list(
            zip(["West", "East", "North", "South"], names, ["Stage", "Info", "Registration", "Tickets"])
        ),
    )
    hours = [(p, hm(rng.randrange(400, 695)), hm(rng.randrange(765, 1185))) for p in names]
    p, s, e = hours[0]
    grid("Rota.csv", "Volunteer,Start,End", hours)
    ex["roster"] = [p + " · starts at " + s, p + " · finishes at " + e, p + " · starts at " + s]
    ids = rng.sample(
        [
            "Lark",
            "Fawn",
            "Azure",
            "Turtle",
            "Alpine",
            "Lakeview",
            "Keystone",
            "Vivid",
            "Silver",
            "Oak",
            "Mauve",
            "Orchid",
        ],
        3,
    )
    a, b, c = ids
    v1 = dict(zip(ids, rng.sample(range(25, 84), 3)))
    v2 = dict(zip(ids, rng.sample(range(105, 208), 3)))
    rows = [
        ("Clips", a, v1[a] - 10, "Approved"),
        ("Pads", a, 10, "Approved"),
        ("Rags", b, v1[b], "Approved"),
        ("Cards", c, v1[c], "Approved"),
        ("Boats", c, 606 + i, "Cancelled"),
    ]
    rows += list(
        zip(["Grommets", "Folders", "Sheets"], ids, [v2[k] - v1[k] for k in ids], ["Pending"] * 3)
    )
    grid("Purchase.csv", "Part,Supplier,Quantity,Status", rows)

    def rank(v):
        return [(k, str(v[k])) for k in sorted(v, key=v.get, reverse=True)]

    ex["procurement"] = [rank(v1), rank(v2), rank(v2)]
    labels = rng.sample(
        ["Bases", "Forks", "Tiles", "Pins", "Cups", "Cans", "Brooms", "Buckets", "Tongs", "Tubes"], 5
    )
    targets = rng.sample(range(162, 382), 5)
    diff = rng.sample(range(2, 150), 3) + [0, -rng.randrange(1, 79)]
    stock = [(l, t, t - d) for l, t, d in zip(labels, targets, diff)]
    grid("Pantry.csv", "Item,Target,On hand", stock)
    lack = sorted([(l, str(n), str(t), str(t - n)) for l, t, n in stock if n < t])
    ex["inventory"] = [lack, lack]
    due = rng.randrange(31, 162) * 6
    tax, paid = rng.randrange(8, 59), rng.randrange(75, 190)
    fs["Service.txt"] = (
        f"Client invoice\nRental: ${due + paid - tax}.00\nTax: ${tax}.00\n"
        f"Payments received: ${paid}.00\nBalance due: ${due}.00\nAccount code: AMS-{370 + i}\n"
    )
    ex["costs"] = [
        f"Balance due: Service ${due}.00.",
        f"{due} ÷ 3 = {due // 3}",
        f"{due} ÷ 6 = {due // 6}",
    ]
    t = rng.randrange(770, 1220)
    d = rng.randrange(16, 100)
    lines = [
        "The history lecture starts at " + hm(rng.randrange(410, 715)) + ".",
        "The glass demo starts at " + hm(t) + ".",
    ]
    rng.shuffle(lines)
    fs["Talks.md"] = (
        "Notices\n"
        + " ".join(lines)
        + f" Both last {d} minutes. Allow {rng.randrange(3, 15)} minutes to walk."
    )
    ex["program"] = [
        hm(t),
        f"{hm(t + d)} ({hm(t)} + {d} minutes).",
        f"{(t + d) // 60:02}:{(t + d) % 60:02}",
    ]
    return fs, ex


def normalize(line, group):
    m = re.search(r' (answer|new) (".+")$', line)
    if not m:
        return line
    body = json.loads(m[2])
    if group not in ("inventory", "procurement"):
        return body
    if m[1] == "new":
        table = list(csv.reader(io.StringIO(body)))
        header = table[0]
        rows = list(map(tuple, table[1:]))
    else:

        def fields(l):
            return list(map(str.strip, l.split("·")))

        header = fields(body.splitlines()[1])
        rows = list(map(tuple, map(fields, body.splitlines()[2:])))
    cols = (
        ["Item", "On hand", "Target", "Shortfall"]
        if group == "inventory"
        else ["Supplier", "Total Quantity"]
    )
    if header != cols:
        return ["Unexpected column labels", header]
    if group == "inventory":
        if (
            m[1] == "answer"
            and body.splitlines()[0] != f"Total shortfall = {sum(int(x[3]) for x in rows)}"
        ):
            return "Incorrect total"
        return sorted(rows)
    return rows


def trial(seed, filename, dataset_digest):
    global rng
    rng = random.Random(seed)
    casesets = json.loads((kit / "Examples" / filename).read_bytes())
    assert len(casesets) == 4
    sets = [build(i) for i in range(16)]
    assert hashlib.sha256(json.dumps(sets).encode()).hexdigest() == dataset_digest
    passed = 0
    cases = 0
    # Hidden folders are intentionally ineligible as assistant input.
    with tempfile.TemporaryDirectory(dir=kit / "Fixtures", prefix="Synthetic-") as tmp:
        for i, (src, ex) in enumerate(sets):
            with tempfile.TemporaryDirectory(dir=tmp, prefix="change") as d:
                for name, data in src.items():
                    (Path(d) / name).write_text(data)
                requests = Path(d).parent / (Path(d).name + ".json")
                requests.write_text(json.dumps(casesets[i % 4]))
                r = sp.run(
                    [str(kit / ".build/VoiceWorkflowCheck"), d, str(requests)],
                    cwd=kit / ".build",
                    timeout=70,
                    check=True,
                    text=True,
                    capture_output=True,
                )

                lines = r.stdout.splitlines()
                assert len(lines) == 14
                j = 0
                for group, steps in ex.items():
                    done = True
                    for idx, expected in enumerate(steps, 1):
                        line = lines[j]
                        j += 1
                        assert line.startswith(group + " " + str(idx) + " ")
                        seen = normalize(line, group)
                        ok = expected == seen
                        if not ok:
                            print(i, group, idx, str(expected)[:144], str(seen)[:144], flush=True)
                        passed += int(ok)
                        done &= ok

                    cases += int(done)
            print(i + 1, passed, cases, flush=True)
    print(filename, passed, "of 224 requests.", cases, "of 80 sequences.")
    return cases == 80


if __name__ == "__main__":
    sp.run(
        [
            sys.executable,
            "-B",
            str(kit / "Tools/check.py"),
            "VoiceWorkflowCheck",
            "../Fixtures/Variation",
            str(plans),
        ],
        cwd=kit,
        stdout=sp.DEVNULL,
        check=True,
    )
    a = trial(
        37129083, "requests.json", "324d29062ad68477ffd9460279cb40286055fa336e7ed5418bbe330f9bc3e59e"
    )
    b = trial(
        1457753, "variations.json", "3fe9adf4105dbc0da3614881a4d8e9709a5654103ef468d5841a3e193f4cc7c9"
    )
    if not (a and b):
        raise SystemExit(1)
