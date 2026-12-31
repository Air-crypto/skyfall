"""Offline optional 3D checks. No microphone, window, assistant or user input."""

import argparse
import asyncio
import base64
import json
import os
from pathlib import Path
import statistics
import tempfile
import time

PACK = "sculpture-1.bin"
PACK_BYTES = 1_767_072_560
STRIDE = 9
COUNT = 4096


def check(value, message):
    if not value:
        raise ValueError(message)


async def invalid_models(helper):
    with tempfile.TemporaryDirectory(prefix="skyfall-weights-") as folder:
        env = dict(os.environ, SKYFALL_MODEL_PATH=folder)
        weight = Path(folder) / PACK
        for state in ("missing", "truncated", "wrong digest", "link"):
            if state == "truncated":
                weight.write_bytes(b"malformed")
            if state == "wrong digest":
                # A sparse dummy exercises validation of the contents even
                # when the byte count matches. No actual weights are used.
                with weight.open("wb") as stream:
                    stream.truncate(PACK_BYTES)
            if state == "link":
                target = weight.rename(Path(folder) / "stub")
                weight.symlink_to(target.name)
            process = await asyncio.create_subprocess_exec(
                helper, "--points", env=env, stdin=asyncio.subprocess.DEVNULL,
                stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.DEVNULL,
            )
            try:
                output, _ = await asyncio.wait_for(process.communicate(), 10)
                check(process.returncode == 1 and not output, f"accepted {state} model")
            finally:
                if process.returncode is None:
                    process.kill()
                    await process.wait()


def surface(row):
    raw = base64.b64decode(row["cloud"], validate=True)
    check(len(raw) == COUNT * STRIDE, "incorrect point count")
    for axis in range(3):
        coords = raw[axis::STRIDE]
        check(max(coords) - min(coords) > 10, "flat surface")
    positions = {raw[i:i + 3] for i in range(0, len(raw), STRIDE)}
    check(len(positions) > COUNT // 2, "collapsed geometry")
    return raw


async def exercise(process):
    start = time.monotonic

    def send(ticket, subject):
        line = json.dumps(dict(id=ticket, words=subject, sketch=False, accent=False))
        process.stdin.write(line.encode() + b"\n")

    async def receive(ticket):
        line = await asyncio.wait_for(process.stdout.readline(), timeout=45)
        check(line, "helper exited before reply. Check the installed model pack")
        row = json.loads(line)
        check(row["id"] == ticket and row["plan"] == "", "unexpected reply")
        return row

    async def shape(ticket, caption):
        before = start()
        send(ticket, caption)
        row = await receive(ticket)
        elapsed = (start() - before) * 1000
        check(row["finished"] is False, "missing early surface")
        front = surface(row)
        last = await receive(ticket)
        end = (start() - before) * 1000
        check(last["finished"] is True, "missing full geometry")
        full = surface(last)
        check(front != full, "preview reused as volume")
        return (round(elapsed, 1), round(end, 1)), full

    cold, _ = await shape(1, "canoe")
    send(2, "red fox")
    check((await receive(2))["finished"] is False, "missing preview")
    for index in range(3, 13):
        send(index, "green glass")
    replaced, bike = await shape(13, "mountain bike")
    for index, label in enumerate(["//invalid.example/", "code 12345", "9" * 74], 14):
        send(index, label)
        row = await receive(index)
        check(row["finished"] is True and not row.get("cloud"), "invalid caption accepted")
    _, repeated = await shape(17, "mountain bike")
    check(sum(abs(a - b) for a, b in zip(repeated, bike)) / len(bike) < 1,
          "repeat drifted after rejected input")
    timings = []
    for index, label in enumerate(["paper airplane", "dining chair", "lighthouse",
                                   "saxophone", "backpack", "blackbird"], 18):
        timing, cloud = await shape(index, label)
        check(cloud != bike, "stale output")
        timings.append(timing)
    process.stdin.close()
    check(await asyncio.wait_for(process.wait(), timeout=10) == 0, "helper did not exit")
    medians = [round(statistics.median(col), 1) for col in zip(*timings)]
    print(json.dumps(dict(units="ms", columns=["surface", "volume"], cold=cold,
                          replaced=replaced, warm=timings, warm_median=medians)))


async def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path, help="Path to a built Skyfall.app")
    parser.add_argument("--invalid-only", action="store_true", help="No weights needed")
    args = parser.parse_args()
    binary = args.app.resolve() / "Contents/Helpers/SkyfallVisuals"
    await invalid_models(binary)
    if args.invalid_only:
        return
    process = await asyncio.create_subprocess_exec(
        binary, "--points", stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE,
    )
    try:
        await exercise(process)
    finally:
        if process.returncode is None:
            process.kill()
            await process.wait()


if __name__ == "__main__":
    asyncio.run(main())
