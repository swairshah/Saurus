#!/usr/bin/env python3
"""Run the end-to-end checks listed in scripts/checks.toml.

    python3 scripts/verify.py --list
    python3 scripts/verify.py --tier fast
    python3 scripts/verify.py --tier rex --keep-going
    python3 scripts/verify.py --only check_keymap

Each check runs in its own process group with a timeout. Exit status 0 is a
pass, 77 is a skip and anything else is a failure. The run fails if any check
fails, and with --strict also if any check is skipped. It refuses to start
when the manifest and the scripts/check_* files disagree.
"""

import argparse
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import threading
import time

SCRIPTS = Path(__file__).resolve().parent
ROOT = SCRIPTS.parent
MANIFEST = SCRIPTS / "checks.toml"
TIERS = ("fast", "rex", "desktop", "capture", "linux-vm")
RUNNERS = ("python", "bash", "exec", "uv")
SKIP = 77
KEYS = {"script", "name", "tier", "timeout", "runner", "args", "env", "setup", "requires", "modules",
        "uv_fallback", "needs_rex", "release", "manual", "also", "note"}
REX = os.environ.get("REX_CLI", "/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex")


class ManifestError(Exception):
    pass


def parse(text):
    """Read the manifest's TOML subset: tables, arrays of tables and JSON-compatible values."""
    data = {}
    table = data
    for number, raw in enumerate(text.splitlines(), 1):
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        if line.startswith("[[") and line.endswith("]]"):
            table = {}
            data.setdefault(line[2:-2].strip(), []).append(table)
        elif line.startswith("[") and line.endswith("]"):
            table = data
            for part in line[1:-1].strip().split("."):
                table = table.setdefault(part, {})
        else:
            key, found, value = line.partition("=")
            try:
                if not found:
                    raise ValueError("expected key = value")
                table[key.strip()] = json.loads(value)
            except ValueError as error:
                raise ManifestError(f"{MANIFEST.name}:{number}: {error}: {line}") from None
    return data


def load():
    text = MANIFEST.read_text()
    data = parse(text)
    try:
        import tomllib
    except ImportError:
        pass
    else:
        # Where a real parser exists, hold the subset reader to it.
        if tomllib.loads(text) != data:
            raise ManifestError(f"{MANIFEST.name} uses TOML outside the subset verify.py reads on Python 3.10")
    checks, problems, names = data.get("check", []), [], set()
    setups = data.get("setup", {})
    for check in checks:
        script = check.get("script", "?")
        name = check.setdefault("name", script.rsplit(".", 1)[0])
        if name in names:
            problems.append(f"{name}: listed twice; give one entry its own name")
        names.add(name)
        if not (SCRIPTS / script).is_file():
            problems.append(f"{name}: scripts/{script} does not exist")
        if check.get("tier") not in TIERS:
            problems.append(f"{name}: tier must be one of {', '.join(TIERS)}")
        if not isinstance(check.get("timeout"), int) or check["timeout"] <= 0:
            problems.append(f"{name}: timeout must be a positive number of seconds")
        if check.get("runner", "python") not in RUNNERS:
            problems.append(f"{name}: runner must be one of {', '.join(RUNNERS)}")
        for key in sorted(set(check) - KEYS):
            problems.append(f"{name}: unknown key {key}")
        for step in check.get("setup", []):
            if step not in setups:
                problems.append(f"{name}: no [setup.{step}] table")
        for entry in check.get("env", []):
            if "=" not in entry:
                problems.append(f"{name}: env entry {entry!r} is not NAME=value")
    listed = {check.get("script") for check in checks}
    for path in sorted(SCRIPTS.glob("check_*")):
        if path.suffix in (".py", ".sh") and path.name not in listed:
            problems.append(f"scripts/{path.name} is not listed in {MANIFEST.name}")
    if problems:
        raise ManifestError("\n".join(problems))
    return checks, setups


def expand(values):
    return [value.replace("{root}", str(ROOT)) for value in values]


def environment(entries):
    return dict(entry.split("=", 1) for entry in expand(entries))


def importable(modules):
    probe = subprocess.run([sys.executable, "-c", "import " + ", ".join(modules)],
                           capture_output=True, timeout=60, check=False)
    return probe.returncode == 0


def command(check):
    """Return (argv, None), or (None, reason) when the machine cannot run this check."""
    script = str(SCRIPTS / check["script"])
    runner = check.get("runner", "python")
    modules = check.get("modules")
    if runner == "python" and modules and not importable(modules):
        if not check.get("uv_fallback"):
            return None, f"Python cannot import {', '.join(modules)}"
        runner = "uv"
    if runner == "uv":
        if not shutil.which("uv"):
            return None, "uv is not installed"
        argv = ["uv", "run", "--script", script]
    elif runner == "bash":
        argv = ["bash", script]
    elif runner == "exec":
        argv = [script]
    else:
        argv = [sys.executable, script]
    return argv + expand(check.get("args", [])), None


def display(check):
    words = list(check.get("env", []))
    runner = check.get("runner", "python")
    words += {"python": ["python3"], "bash": ["bash"], "exec": [], "uv": ["uv", "run", "--script"]}[runner]
    return " ".join(words + ["scripts/" + check["script"]] + check.get("args", []))


def gui_session():
    try:
        manager = subprocess.run(["launchctl", "managername"], capture_output=True, text=True, timeout=10, check=False)
    except (OSError, subprocess.TimeoutExpired):
        return False
    return manager.stdout.strip() == "Aqua"


def screen_recording():
    """True, False, or None when PyObjC is missing and the answer is unknown."""
    probe = subprocess.run([sys.executable, "-c",
                            "import Quartz, sys; sys.exit(0 if Quartz.CGPreflightScreenCaptureAccess() else 3)"],
                           capture_output=True, timeout=60, check=False)
    return {0: True, 3: False}.get(probe.returncode)


class Machine:
    """What this machine offers, probed once and only when a selected check asks."""

    def __init__(self):
        self.cache = {}

    def ask(self, key, probe):
        if key not in self.cache:
            self.cache[key] = probe()
        return self.cache[key]

    def missing(self, check):
        """Why this check cannot run here, or None."""
        tier = check["tier"]
        if sys.platform != "darwin" and tier != "fast":
            return f"the {tier} tier needs macOS"
        if tier != "fast" and check.get("needs_rex", True) and not self.ask("rex", lambda: os.access(REX, os.X_OK)):
            return f"the Rex CLI is not executable at {REX} (set REX_CLI)"
        if tier in ("desktop", "capture") and not self.ask("gui", gui_session):
            return "no logged-in GUI session (launchctl managername is not Aqua)"
        if tier == "capture":
            granted = self.ask("capture", screen_recording)
            if granted is None:
                return "PyObjC (Quartz) is not importable, so Screen Recording cannot be confirmed"
            if not granted:
                return "Screen Recording is not granted to this terminal"
        for need in check.get("requires", []):
            found = os.access(need, os.X_OK) if os.path.isabs(need) else shutil.which(need)
            if not found:
                return f"{need} is not installed"
        return None


def stop(proc):
    """End the check's whole process group: servers, shells and helpers it left running."""
    def signal_group(sig):
        try:
            os.killpg(proc.pid, sig)
            return True
        except (ProcessLookupError, PermissionError):
            # No members left. macOS reports a group of zombies as EPERM.
            return False

    if signal_group(signal.SIGTERM):
        deadline = time.monotonic() + 5
        while time.monotonic() < deadline:
            proc.poll()
            if not signal_group(0):
                break
            time.sleep(.1)
        else:
            signal_group(signal.SIGKILL)
    try:
        proc.wait(timeout=5)
    except subprocess.TimeoutExpired:
        pass


def execute(argv, env, cwd, timeout, log, verbose):
    """Run one command in its own process group, with its output in ``log``.

    Returns (status, seconds) where status is an exit code or "timeout".
    ``verbose`` also copies the output to this terminal as it arrives.
    """
    started = time.monotonic()
    with log.open("wb") as stream:
        proc = subprocess.Popen(argv, cwd=cwd, env=env, stdin=subprocess.DEVNULL,
                                stdout=subprocess.PIPE if verbose else stream,
                                stderr=subprocess.STDOUT, start_new_session=True)
        copier = None
        if verbose:
            def copy():
                for chunk in iter(lambda: proc.stdout.read1(65536), b""):
                    stream.write(chunk)
                    sys.stdout.buffer.write(chunk)
                    sys.stdout.buffer.flush()

            copier = threading.Thread(target=copy, daemon=True)
            copier.start()
        try:
            status = proc.wait(timeout=timeout)
        except subprocess.TimeoutExpired:
            status = "timeout"
        finally:
            # Also after a pass or Ctrl-C: nothing from this check may outlive it.
            stop(proc)
            if copier:
                # The pipe closes once every process in the group has gone.
                copier.join(timeout=5)
    return status, time.monotonic() - started


def tail(log, lines=30):
    text = log.read_text(errors="replace").rstrip().splitlines()
    return "\n".join("    " + line for line in text[-lines:])


def run_setup(name, step, logs, verbose):
    env = dict(os.environ, **environment(step.get("env", [])))
    log = logs / f"setup-{name}.log"
    status, _ = execute(expand(step["command"]), env, ROOT / step.get("cwd", "."), step.get("timeout", 900), log, verbose)
    return status == 0, log


def run(checks, setups, options):
    logs = ROOT / ".build/verify"
    logs.mkdir(parents=True, exist_ok=True)
    machine, done, rows, halted = Machine(), {}, [], False
    for check in checks:
        name = check["name"]
        if halted:
            rows.append((check, "not run", 0, "an earlier check failed"))
            continue
        reason = machine.missing(check)
        argv = None
        if reason is None:
            argv, reason = command(check)
        if reason is not None:
            print(f"SKIP  {name}: {reason}", flush=True)
            rows.append((check, "skip", 0, reason))
            if options.strict and not options.keep_going:
                halted = True
            continue
        log = logs / (name.replace(":", "-") + ".log")
        failed_setup = None
        for step in check.get("setup", []):
            if step not in done:
                print(f"      setup {step} ...", flush=True)
                done[step] = run_setup(step, setups[step], logs, options.verbose)
            if not done[step][0]:
                failed_setup = step
                break
        if failed_setup:
            result, seconds, detail = "FAIL", 0, f"setup {failed_setup} failed"
            log = done[failed_setup][1]
        else:
            print(f"RUN   {name}  ({display(check)}, timeout {check['timeout']}s)", flush=True)
            env = dict(os.environ, **environment(check.get("env", [])))
            status, seconds = execute(argv, env, ROOT, check["timeout"], log, options.verbose)
            if status == 0:
                result, detail = "pass", ""
            elif status == SKIP:
                lines = [line for line in log.read_text(errors="replace").splitlines() if line.startswith("SKIP: ")]
                result, detail = "skip", lines[-1][6:] if lines else "exit status 77"
            elif status == "timeout":
                result, detail = "FAIL", f"timed out after {check['timeout']}s"
            else:
                result, detail = "FAIL", f"exit status {status}"
        print(f"{result.upper():5} {name}  {seconds:.1f}s  {detail}".rstrip(), flush=True)
        if result == "FAIL":
            if not options.verbose:
                print(tail(log), flush=True)
            print(f"      log: {log}", flush=True)
        rows.append((check, result, seconds, detail))
        if not options.keep_going and (result == "FAIL" or result == "skip" and options.strict):
            halted = True
    return rows


def table(header, rows):
    widths = [max(len(str(row[i])) for row in [header, *rows]) for i in range(len(header))]
    for row in [header, ["-" * width for width in widths], *rows]:
        print("  ".join(str(cell).ljust(width) for cell, width in zip(row, widths, strict=True)).rstrip())


def select(checks, options):
    wanted = set()
    for value in options.tier or []:
        for part in value.split(","):
            wanted.update(TIERS if part == "all" else [part])
    unknown = wanted - set(TIERS)
    if unknown:
        raise SystemExit(f"unknown tier: {', '.join(sorted(unknown))}")
    only = set(options.only or [])
    known = {check["name"] for check in checks} | {check["script"].rsplit(".", 1)[0] for check in checks}
    if only - known:
        raise SystemExit(f"no such check: {', '.join(sorted(only - known))}")
    chosen = []
    for check in checks:
        named = check["name"] in only or check["script"].rsplit(".", 1)[0] in only
        if only and not named:
            continue
        if wanted and check["tier"] not in wanted:
            continue
        if options.release and not check.get("release"):
            continue
        if check.get("manual") and not named and not options.include_manual:
            continue
        chosen.append(check)
    return chosen


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--tier", action="append", metavar="TIER",
                        help=f"{', '.join(TIERS)} or all; repeat or separate with commas")
    parser.add_argument("--only", action="append", metavar="NAME", help="run this check; repeatable")
    parser.add_argument("--release", action="store_true", help="only the checks scripts/release.sh runs")
    parser.add_argument("--list", action="store_true", help="print the selected checks and exit")
    parser.add_argument("--keep-going", action="store_true", help="continue after a failure")
    parser.add_argument("--strict", action="store_true", help="treat a skipped check as a failure")
    parser.add_argument("--include-manual", action="store_true", help="also select checks marked manual")
    parser.add_argument("--verbose", "-v", action="store_true", help="show each check's output as it runs")
    options = parser.parse_args()
    try:
        checks, setups = load()
    except ManifestError as error:
        print(f"{MANIFEST.name} is out of step with scripts/:\n{error}", file=sys.stderr)
        return 2
    if not (options.tier or options.only or options.release or options.list):
        parser.error("choose --tier, --only, --release or --list")
    chosen = select(checks, options)
    if options.list:
        if not (options.tier or options.only or options.release):
            chosen = checks
        table(["check", "tier", "timeout", "release", "command"],
              [[c["name"], c["tier"], f"{c['timeout']}s", "yes" if c.get("release") else "",
                display(c) + (f"   [manual: {c['manual']}]" if c.get("manual") else "")] for c in chosen])
        counts = {tier: sum(c["tier"] == tier for c in chosen) for tier in TIERS}
        manual = sum(bool(c.get("manual")) for c in chosen)
        print(f"\n{len(chosen)} checks: " + ", ".join(f"{n} {tier}" for tier, n in counts.items() if n)
              + (f" ({manual} of them manual)" if manual else ""))
        return 0
    if not chosen:
        print("No check matches that selection.", file=sys.stderr)
        return 2
    rows = run(chosen, setups, options)
    print()
    table(["check", "tier", "result", "seconds", "detail"],
          [[c["name"], c["tier"], result, f"{seconds:.1f}", detail] for c, result, seconds, detail in rows])
    count = {key: sum(result == key for _, result, _, _ in rows) for key in ("pass", "skip", "FAIL", "not run")}
    print(f"\n{count['pass']} passed, {count['skip']} skipped, {count['FAIL']} failed"
          + (f", {count['not run']} not run" if count["not run"] else "")
          + (" (--strict: a skip is a failure)" if options.strict and count["skip"] else ""))
    bad = count["FAIL"] or count["not run"] or (options.strict and count["skip"])
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
