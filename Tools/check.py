"""Compile and run deterministic checks in .build/. Live Mac control is never required."""

import argparse
import os
import subprocess
from pathlib import Path

from build import BUILD, FRAMEWORKS, ROOT, SRC, build, flags, link, modules
from fetch import speaker_assets

STANDARD = [
    "AcousticCheck",
    "MathCheck",
    "ReadingCheck",
    "TransferCheck",
    "QuantityCheck",
    "GuardCheck",
    "VisualCheck",
    "VisualPackCheck",
    "PointGeometryCheck",
    "SessionCheck",
    "IntentCheck",
    "MemoryCheck",
    "ConversationCheck",
    "ThreadsCheck",
    "AnalysisCheck",
    "GeneralCheck",
    "HandoffCheck",
    "PageCheck",
    "ReferenceCheck",
    "BrowserDataCheck",
    "BrowserPlanCheck",
    "ControlPathCheck",
    "RefinementCheck",
    "CarryCheck",
    "NamedScheduleCheck",
    "UtteranceCheck",
    "ArchiveCheck",
    "RowsCheck",
    "ContextCheck",
    "WorkflowCheck",
    "IntegratedCheck",
    "Test",
]
OPTIONAL = [
    "WorkerCheck",
    "CheckProfile",
    "EnergyCheck",
    "IntentScoringCheck",
    "DirectIntentCheck",
    "PassageCheck",
    "VoiceWorkflowCheck",
    "VoiceTimingCheck",
    "AgingCheck",
]


def run(name, arguments):
    print(f"→ {name}", flush=True)
    if name == "VisualCheck":
        (BUILD / "visual-cities.tsv").write_bytes((ROOT / "config/visual-cities.tsv").read_bytes())
    session = SRC / "SkyfallSession"
    source = ROOT / "Tests" / f"{name}.swift"
    exe = BUILD / name
    options = [*flags(), "-parse-as-library"]
    files = [source]
    links = []
    if name == "PointGeometryCheck":
        files.append(SRC / "SkyfallApp/ParticleWire.swift")
        visual = SRC / "SkyfallVisuals"
        files.extend(sorted(p for p in visual.glob("Point*.swift") if p.name != "PointWorker.swift"))
    elif name in ("MathCheck", "WorkerCheck"):
        files.append(session / "LocalMath.swift")
        if name == "WorkerCheck":
            files.append(session / "OfflineReader.swift")
    else:
        files.extend(modules())
        links = link(FRAMEWORKS)
    if not exe.exists() or any(
        x.stat().st_mtime > exe.stat().st_mtime for x in files + [Path(__file__)]
    ):
        subprocess.run([*options, *files, *links, "-o", exe], check=True, timeout=360)
    env = {**os.environ, "SKYFALL_SHERPA_LIB": str(FRAMEWORKS / "libsherpa-onnx-c-api.dylib")}
    if name in ("EnergyCheck", "IntentScoringCheck", "DirectIntentCheck", "BrowserPlanCheck"):
        env.update(
            MallocSpaceEfficient="1",
            SKYFALL_LITERT_LIB=str(FRAMEWORKS / "liblitert-lm.dylib"),
            SKYFALL_DISPATCH_LIB_DIR=str(FRAMEWORKS),
        )
    subprocess.run([exe, *arguments], cwd=BUILD, env=env, check=True, timeout=600)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("check", nargs="?", choices=STANDARD + OPTIONAL)
    parser.add_argument("args", nargs=argparse.REMAINDER)
    config = parser.parse_args()
    build()
    names = [config.check] if config.check else STANDARD
    if any(name in names for name in ("Test", "CheckProfile", "EnergyCheck")):
        speaker_assets(tests=True)
    elif "VoiceTimingCheck" in names:
        speaker_assets()
    for name in names:
        run(name, config.args)
    print(f"Passed {len(names)} test executables.")
