"""Prepare a signed disk image and a signed Sparkle appcast. Never uploads anything."""

import os
import plistlib
import re
import subprocess
import tempfile
import xml.etree.ElementTree as ET
from pathlib import Path

import build
import package
import sparkle
from runtime import BUILD, digest, require

TAG = "v" + package.VERSION
DESTINATION = BUILD / "releases" / TAG
NAMESPACE = "http://www.andymatuschak.org/xml-namespaces/sparkle"
TOOL = sparkle.ROOT / "bin/sign_update"
DISK = "Skyfall.dmg"
FEED = "appcast.xml"


def validate(app, identity):
    require(re.fullmatch(r"[a-fA-F0-9]{40}", identity), "Specify a local signing identity.")
    expected = {**package.metadata(), **sparkle.options()}
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    require(info == expected, "Unexpected bundle version, flags or updater configuration")
    subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", app], check=True)
    rule = f'=identifier "{package.IDENTIFIER}" and certificate leaf = H"{identity}"'
    result = subprocess.run(["/usr/bin/codesign", "--verify", "-R", rule, app],
                            check=False, capture_output=True)
    require(result.returncode == 0, "Unexpected code signing certificate")
    root = app.resolve()
    for file in root.rglob("*"):
        if file.is_symlink():
            require(not os.path.isabs(os.readlink(file)) and file.resolve().is_relative_to(root)
                    and file.exists(), f"Unexpected link {file.name}")
        elif file.is_file():
            require(file.name not in {"owner.json", ".DS_Store"} and
                    file.suffix not in {".gguf", ".onnx", ".litertlm", ".wav", ".log", ".jsonl", ".p12",
                                        ".pem", ".sealed", ".keychain", ".key", ".mobileprovision"},
                    f"Unexpected release file {file.name}")
            data = file.read_bytes().lower()
            for marker in [str(Path.home()), str(BUILD.parent), "-----BEGIN PRIVATE KEY-----"]:
                require(marker.lower().encode() not in data, f"Private build data in {file.name}")


def check_release(staging):
    binary = staging / "SkyfallReleaseTests"
    subprocess.run([
        *build.flags(), "-parse-as-library", "-D", "SKYFALL_RELEASE",
        "-F", sparkle.ROOT, "-framework", "Sparkle", "-Xlinker", "-rpath", "-Xlinker", sparkle.ROOT,
        build.SRC / "SkyfallApp/SoftwareUpdates.swift", build.ROOT / "Tests/UpdateCheck.swift",
        *build.modules(), *build.link(build.FRAMEWORKS), "-o", binary,
    ], check=True)
    subprocess.run([binary, package.APP], check=True)


def sign(*args):
    return subprocess.check_output([TOOL, "--account", sparkle.ACCOUNT, *args], text=True).strip()


def appcast(disk):
    signature = sign("-p", disk)
    sign("--verify", disk, signature)
    ET.register_namespace("sparkle", NAMESPACE)
    rss = ET.Element("rss", version="2.0")
    channel = ET.SubElement(rss, "channel")
    ET.SubElement(channel, "title").text = "Skyfall"
    ET.SubElement(channel, f"{{{NAMESPACE}}}bundleIdentifier").text = package.IDENTIFIER
    item = ET.SubElement(channel, "item")
    ET.SubElement(item, "title").text = "Skyfall " + package.VERSION
    ET.SubElement(item, f"{{{NAMESPACE}}}version").text = str(package.BUILD_NUMBER)
    ET.SubElement(item, f"{{{NAMESPACE}}}shortVersionString").text = package.VERSION
    ET.SubElement(item, f"{{{NAMESPACE}}}minimumSystemVersion").text = package.metadata()["LSMinimumSystemVersion"]
    ET.SubElement(item, f"{{{NAMESPACE}}}hardwareRequirements").text = "arm64"
    ET.SubElement(item, "link").text = f"{sparkle.REPOSITORY}/releases/tag/{TAG}"
    ET.SubElement(item, "enclosure", {
        "url": f"{sparkle.REPOSITORY}/releases/download/{TAG}/{disk.name}",
        "type": "application/octet-stream",
        "length": str(disk.stat().st_size),
        f"{{{NAMESPACE}}}edSignature": signature,
    })
    ET.indent(rss)
    xml = disk.parent / FEED
    ET.ElementTree(rss).write(xml, encoding="utf-8", xml_declaration=True)
    sign("-p", xml)
    sign("--verify", xml)
    subprocess.run(["xcrun", "swift", "-module-cache-path", BUILD / "cache",
                    "-vfsoverlay", BUILD / "overlay.json", Path(__file__).with_name("VerifyUpdate.swift"),
                    sparkle.PUBLIC_KEY, xml, disk, signature], check=True)


def publishable(identity):
    sparkle.prepare()
    validate(package.APP, identity)
    require(not DESTINATION.exists(), f"Remove the previous staging directory for {TAG} first.")
    DESTINATION.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=DESTINATION.parent) as temp:
        check_release(Path(temp))
        volume = Path(temp) / "volume"
        volume.mkdir()
        staged = volume / package.APP.name
        subprocess.run(["/usr/bin/ditto", "--norsrc", "--noextattr", "--noacl", "--noqtn",
                        package.APP, staged], check=True)
        validate(staged, identity)
        (volume / "Applications").symlink_to("/Applications")
        output = Path(temp) / "assets"
        output.mkdir()
        disk = output / DISK
        subprocess.run(["/usr/bin/hdiutil", "create", "-quiet", "-fs", "HFS+",
                        "-format", "UDZO", "-volname", "Skyfall", "-srcfolder", volume, disk], check=True)
        subprocess.run(["/usr/bin/hdiutil", "verify", "-quiet", disk], check=True)
        appcast(disk)
        (output / "SHA256SUMS").write_text(
            "".join(f"{digest(f)}  {f.name}\n" for f in [disk, output / FEED])
        )
        output.rename(DESTINATION)
    print(f"Verified release assets at .build/releases/{TAG}")


if __name__ == "__main__":
    publishable(os.environ.get("SIGNING_IDENTITY", ""))
