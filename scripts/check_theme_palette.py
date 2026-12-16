#!/usr/bin/env python3
"""Compare terminal colors inside both packaged Mac apps on private servers.

Run after scripts/build.sh with Rex installed. Add --cross to include both
mixed client/server combinations. The test uses separate disposable profiles.
"""
import argparse
import json
import re
import sys

from check_rex_desktop import desktop, wait_for
from compare import REX, ROOT, SAURUS, endpoint

# Query in small batches so the PTY input buffer never overflows. Publish
# a whole sample atomically, even while the Mac is switching themes.
PROBE = r"""
import json, os, re, select, sys, time, tty
from pathlib import Path

tty.setraw(0)
dest = Path(sys.argv[1])
keys = ["10", "11", "12"] + ["4;" + str(i) for i in range(256)]
reply = re.compile(rb"\033\]([0-9;]+);rgb:([0-9a-fA-F]{4}/[0-9a-fA-F]{4}/[0-9a-fA-F]{4})")
while True:
    while not (dest / "ask").exists():
        time.sleep(.005)
    (dest / "ask").unlink()
    if (dest / "single").exists():
        # The server and viewer must not both answer a single request.
        (dest / "single").unlink()
        os.write(1, b"\033[6n\033]4;75;?\007\033[?996n\033[c\033[>c")
        data = b""
        while select.select([0], [], [], .25)[0]:
            data += os.read(0, 8192)
        (dest / "sample").write_bytes(data)
        (dest / "sample").replace(dest / "answers")
        continue
    colors = {}
    for i in range(0, len(keys), 32):
        data = b""
        batch = keys[i:i + 32]
        os.write(1, "".join("\033]" + key + ";?\007" for key in batch).encode())
        deadline = time.monotonic() + .5
        while time.monotonic() < deadline:
            if select.select([0], [], [], .05)[0]:
                data += os.read(0, 8192)
            for label, value in reply.findall(data):
                colors[label.decode()] = "".join(c[:2] for c in value.decode().split("/")).upper()
            if all(key in colors for key in batch):
                break
    (dest / "sample").write_text(json.dumps(colors))
    (dest / "sample").replace(dest / "colors")
"""


def samples(reference, server):
    catalog = json.loads((ROOT / "Sources/Saurus/ColorSchemes.json").read_bytes())
    result = {}
    with endpoint(server) as lab:
        lab("new", "Palette", "--shell=none", "--", sys.executable, "-u", "-c", PROBE, str(lab.home))
        with desktop(lab, reference, fresh=reference, test_actions=reference) as client:
            def perform(action, **args):
                lab("-C", client, "do", "client." + action, *[f"{k}={v}" for k, v in args.items()])

            def read():
                path = lab.home / "colors"
                path.unlink(missing_ok=True)
                (lab.home / "ask").touch()
                wait_for("OSC color replies", path.exists, 8)
                return json.loads(path.read_bytes())

            def record(key, ready=None):
                # Acknowledging an action can precede the renderer's update.
                # When probing an unknown selection, wait for a stable read.
                previous = None
                for _ in range(8):
                    colors = read()
                    if len(colors) == 259 and (ready(colors) if ready else colors == previous):
                        result[key] = colors
                        return
                    previous = colors
                raise AssertionError((reference, key, len(colors), colors.get("11"), colors.get("4;20")))

            for mode in ("dark", "light"):
                perform("appearance.switch_mode", mode=mode)
                record(("default", mode))
            for space in ("colors", "p3"):
                perform("setting.terminal.colors.display_p3", value=str(space == "p3").lower())
                for mode in ("dark", "light"):
                    perform("appearance.switch_mode", mode=mode)
                    for theme in catalog:
                        if theme["dark"] != (mode == "dark"):
                            continue
                        name = theme["name"].lower().replace(" ", "-")
                        perform("theme.change", name=name)
                        for enabled in (True, False):
                            if not enabled:
                                perform(f"setting.themes.{mode}.extended_palette", value="false")
                            record((space, name, enabled),
                                   lambda c: c["11"] == theme[space][:6] and (c["4;20"] == "0000D7") != enabled)
                            if not enabled:
                                perform(f"setting.themes.{mode}.extended_palette", value="true")
                    print("Rex" if reference else "Saurus", "on", "Rex" if server == REX else "Saurus",
                          mode, space, len(result), "samples", flush=True)
            perform("setting.terminal.colors.display_p3", value="false")
            for i, fragment in enumerate(("btrcrm", "abyssal-trench", "merino light", "merino",
                                          "co", "silver", "tund", "ash", "light", "spt", "ink")):
                perform("theme.change", name=fragment)
                record(("fragment", i, fragment))
            for mode in ("light", "dark"):
                perform("appearance.switch_mode", mode=mode)
                record(("restored", mode))
            perform("setting.themes.light.palette", value="coast")
            perform("appearance.switch_mode", mode="light")
            record(("partial", "coast"))
            for mode, invalid in (("light", "merino-dark"), ("dark", "Coastal Linen")):
                try:
                    perform(f"setting.themes.{mode}.palette", value=invalid)
                except ValueError as exc:
                    assert "invalid_value" in str(exc), exc
                else:
                    raise AssertionError((mode, invalid))
            record(("unchanged", "light"))
            for name, mode in (("coastal-linen", 2), ("abyssal-trench", 1)):
                perform("theme.change", name=name)
                expected = result[("colors", name, True)]
                wait_for(name, lambda: read() == expected)
                answers = lab.home / "answers"
                answers.unlink(missing_ok=True)
                (lab.home / "single").touch()
                (lab.home / "ask").touch()
                wait_for("cursor, color and device reports", answers.exists)
                data = answers.read_bytes()
                assert len(re.findall(rb"\033\[\d+;\d+R", data)) == 1, data[:300]
                assert data.count(b"\033]4;75;") == 1, data[:300]
                assert data.count(b"\033[?997;") == 1 and f"\033[?997;{mode}n".encode() in data, data
                assert data.count(b"\033[?62;22c") == data.count(b"\033[>1;0;0c") == 1, data
    return result


def compare(original, local):
    assert original.keys() == local.keys()
    differences = [(k, index, value, local[k].get(index)) for k, colors in original.items()
                   for index, value in colors.items() if local[k].get(index) != value]
    assert not differences, (len(differences), differences[:5])
    print(len(local), "samples with 259 OSC replies each matched, including defaults and mode switches.",
          flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cross", action="store_true")
    args = parser.parse_args()
    original = samples(True, REX)
    compare(original, samples(False, SAURUS))
    if args.cross:
        compare(original, samples(False, REX))
        compare(original, samples(True, SAURUS))
