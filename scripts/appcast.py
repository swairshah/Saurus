"""Produce a signed Sparkle feed for one or more sibling Saurus archives."""

import argparse
import os
from pathlib import Path
import plistlib
import re
import subprocess
from tempfile import TemporaryDirectory
import xml.etree.ElementTree as ET
from zipfile import ZipFile

ROOT = Path(__file__).resolve().parents[1]
TOOLS = ROOT / ".build/artifacts/sparkle/Sparkle/bin"
SEED = Path(os.environ.get("SAURUS_UPDATE_SEED_FILE", ROOT / ".build/updates/ed25519"))
NAMESPACE = "http://www.andymatuschak.org/xml-namespaces/sparkle"
ET.register_namespace("sparkle", NAMESPACE)


def sparkle(key):
    return "{" + NAMESPACE + "}" + key


def sign(file, *args):
    return subprocess.check_output(
        [TOOLS / "sign_update", "--ed-key-file", SEED, *args, file], text=True
    ).strip()


def create(files):
    public = subprocess.check_output(
        ["swift", ROOT / "scripts/update-key.swift", SEED], text=True
    ).strip()
    folder = files[0].parent.resolve()
    bundle = None
    feed = ET.Element("rss", version="2.0")
    channel = ET.SubElement(feed, "channel")
    ET.SubElement(channel, "title").text = "Saurus"
    seen = set()
    for file in files:
        if file.parent.resolve() != folder or not re.fullmatch(r"Saurus(?:-[a-zA-Z0-9_.-]+)?\.zip", file.name):
            raise ValueError("Use sibling Saurus.zip or Saurus-*.zip release archives")
        if file.is_symlink():
            raise ValueError("Expected a regular release archive")
        with ZipFile(file) as archive:
            info = plistlib.loads(archive.read("Saurus.app/Contents/Info.plist"))
        if info["SUPublicEDKey"] != public:
            raise ValueError("Signing key does not match the public key in this archive")
        identifier = info["CFBundleIdentifier"]
        if bundle is None:
            bundle = identifier
            ET.SubElement(channel, sparkle("bundleIdentifier")).text = bundle
        if identifier != bundle:
            raise ValueError("All archives in a feed must share a bundle identifier")
        version = info["CFBundleShortVersionString"]
        build = info["CFBundleVersion"]
        track = info.get("SaurusReleaseChannel", "stable")
        if track not in ("stable", "preview", "snapshot") or not build.isdigit() or build in seen:
            raise ValueError("Use unique numeric builds with valid release channels")
        seen.add(build)
        item = ET.SubElement(channel, "item")
        ET.SubElement(item, "title").text = f"Saurus {version} ({build})"
        ET.SubElement(item, sparkle("version")).text = build
        ET.SubElement(item, sparkle("shortVersionString")).text = version
        ET.SubElement(item, sparkle("minimumSystemVersion")).text = info["LSMinimumSystemVersion"]
        if track != "stable":
            ET.SubElement(item, sparkle("channel")).text = track
        ET.SubElement(item, "enclosure", {
            "url": file.name, "type": "application/octet-stream", "length": str(file.stat().st_size),
            sparkle("edSignature"): sign(file, "-p"),
        })
    with TemporaryDirectory(dir=folder) as tmp:
        xml = Path(tmp) / "appcast.xml"
        ET.indent(feed)
        ET.ElementTree(feed).write(xml, encoding="utf-8", xml_declaration=True)
        sign(xml)
        sign(xml, "--verify")
        xml.replace(folder / xml.name)
    print(f"Signed {len(seen)} release(s) in {folder / 'appcast.xml'}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", nargs="+", type=Path)
    create(parser.parse_args().archive)
