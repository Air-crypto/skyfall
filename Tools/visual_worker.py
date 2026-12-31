"""Build the signed, inference-only visual worker alongside the app."""

import subprocess

from build import ROOT, SRC, BUILD, flags, link, modules


def build_worker(contents, identity):
    target = contents / "Helpers/SkyfallVisuals"
    target.parent.mkdir(exist_ok=True)
    visual = SRC / "SkyfallVisuals"
    inputs = [SRC / "SkyfallApp/ParticleWire.swift",
              *sorted(visual.glob("Point*.swift")), visual / "main.swift"]
    libs = [p for p in modules() if p.name in ("libSkyfallCore.a", "libSkyfallLiteRT.a")]
    subprocess.run(
        [*flags(), "-O", "-whole-module-optimization", "-module-name", "SkyfallVisuals",
         *(p.relative_to(ROOT) for p in inputs), *libs, *link("@executable_path/../Frameworks"), "-o", target],
        cwd=ROOT, check=True,
    )
    target.chmod(0o755)
    result = subprocess.run(
        ["/usr/bin/codesign", "--force", "--timestamp=none", "--identifier", "local.skyfall.visuals",
         "--sign", identity, target], capture_output=True, text=True,
    )
    if result.returncode:
        raise RuntimeError(result.stderr.replace(identity, "<identity>"))
    subprocess.run(["/usr/bin/codesign", "--verify", "--strict", target], check=True)
    return target
