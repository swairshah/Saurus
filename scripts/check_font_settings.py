"""Compare live Mac font actions, settings and measured PTY cells in isolated profiles."""

import argparse
import json
from pathlib import Path
import plistlib
import subprocess
import time

from check_rex_desktop import desktop, wait_for
from compare import endpoint, REX, SAURUS


def samples(server, reference):
    name = "Rex" if reference else "Saurus"
    result = []
    domain = None
    with endpoint(server) as lab:
        session = json.loads(lab("new", "Fonts", "--json", "--shell=none", "--", "/bin/cat"))
        block = session["initial_windows"][0]["block_ids"][0]

        def grid():
            size = json.loads(lab("block", "call", "size", "-b", block))
            if size.get("owner") and size.get("cell_width_px") and size.get("cell_height_px"):
                return size["cell_width_px"], size["cell_height_px"]

        def saved():
            data = plistlib.loads(subprocess.check_output(["/usr/bin/defaults", "export", domain, "-"]))
            if reference:
                spacing = data.get("Workspace.terminalCharacterSpacing", "0")
                return (float(spacing.rstrip("%")), spacing.endswith("%"),
                        data.get("Workspace.terminalFontName", "Menlo"),
                        data.get("Workspace.terminalFontStyle", ""),
                        data.get("Workspace.terminalFallbackFontNames", []),
                        data.get("Workspace.terminalUsesBoldFace", True),
                        data.get("Workspace.terminalUsesItalicFace", True),
                        data.get("Workspace.terminalAllowsLigatures", True),
                        data.get("Workspace.terminalFontSmoothing", False),
                        data.get("Workspace.terminalSynthesizesMissingStyles", True))
            opts = data.get("preferences", {})
            mode = opts.get("terminal.advanced_fonts.bold_italic", "both")
            fallbacks = opts.get("terminal.advanced_fonts.fallback_fonts", "")
            return (float(opts.get("terminal.advanced_fonts.character_spacing", "0")),
                    opts.get("terminal.advanced_fonts.character_spacing_unit") == "%",
                    data.get("font", "Menlo"), opts.get("terminal.typography.style", ""),
                    fallbacks.split(", ") if fallbacks else [],
                    mode in ("both", "bold_only"), mode in ("both", "italic_only"),
                    opts.get("terminal.advanced_fonts.ligatures", "true") == "true",
                    opts.get("terminal.advanced_fonts.smoothing", "false") == "true",
                    opts.get("terminal.advanced_fonts.synthesize", "true") == "true")

        def record(setting, value, *, reject=False):
            action = "client.setting.terminal." + setting
            try:
                lab("-C", client, "do", action, "--args", json.dumps({"value": value}))
            except ValueError as error:
                assert reject and "(invalid_value)" in str(error), (name, setting, value, str(error))
            else:
                assert not reject, (name, setting, value, "unexpected acceptance")
            # Changing a font publishes the new PTY size asynchronously.
            time.sleep(.18)
            state = saved(), wait_for("terminal size", grid)
            if reject:
                assert state == result[-1][-1], (name, setting, value, state)
            result.append((setting, value, state))

        try:
            with desktop(lab, reference, fresh=reference, test_actions=reference) as client:
                info = lab.home / f"{name} Lab.app/Contents/Info.plist"
                identifier = plistlib.loads(info.read_bytes())["CFBundleIdentifier"]
                assert identifier.startswith("local.saurus.lab.")
                domain = identifier
                wait_for("terminal cell size", grid)
                wait_for("actions", lambda: json.loads(lab("-C", client, "actions", "--json")).get("actions"))
                spacing = "advanced_fonts.character_spacing"
                for text in ("-5px", "20PX", "1 px", "2.0", "+5px", "100%", "35%", "24.5%",
                             "-50%", "1.25%", "2", "-26%", "2e1%"):
                    record(spacing, text)
                for text in ("-6px", "21", "1.5px", "3 %", "-51%", "100.1%", "NaN%", ""):
                    record(spacing, text, reject=True)
                record(spacing, "0px")
                family, style = "typography.font", "typography.style"
                record(style, " bold ")
                record(family, "Helvetica")
                record(family, " mOnAco ")
                record(style, "Bold", reject=True)
                record(family, "MENLO")
                record(style, "bold italic")
                record(style, "BoldItalic", reject=True)
                record(style, "regular")
                record(family, "Menlo-Bold", reject=True)
                record(family, "", reject=True)
                record(style, "italic")
                record(style, "")
                fallbacks = "advanced_fonts.fallback_fonts"
                record(fallbacks, " Monaco , MENLO, monaco , ")
                record(fallbacks, "Menlo, Monaco")
                record(fallbacks, "Monaco, MissingFontForTest", reject=True)
                record(fallbacks, " , ")
                for mode in ("neither", "italic_only", "bold_only", "both"):
                    record("advanced_fonts.bold_italic", mode)
                for namepart, initial in (("ligatures", True), ("smoothing", False), ("synthesize", True)):
                    record("advanced_fonts." + namepart, not initial)
                    record("advanced_fonts." + namepart, initial)
        finally:
            if domain:
                subprocess.run(["/usr/bin/defaults", "delete", domain], check=True)
    print(f"{name} on {Path(server).name} checked {len(result)} settings and PTY cells.", flush=True)
    return result


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cross", action="store_true", help="check both Mac clients against each server")
    args = parser.parse_args()
    expected = samples(REX, True)
    for server, reference in [(SAURUS, False)] + ([(REX, False), (SAURUS, True)] if args.cross else []):
        actual = samples(server, reference)
        assert len(actual) == len(expected)
        differences = [(a, b) for a, b in zip(expected, actual) if a != b]
        assert not differences, differences
        print("Matched all saved values and cell measurements.", flush=True)
