"""Run rexd 0.4.0's non-service integration tests with Saurus as its Rex CLI."""

import argparse
import json
import os
from pathlib import Path
import subprocess
import tempfile

from compare import SAURUS


# Opt into individual tests. Teardown and LaunchAgent tests call launchctl
# even with a temporary HOME, and new tests need review before inclusion.
CASES = """
TestInstallRunAndRemove TestStatusNamesRexOnlyWhileAScriptWatchesIt
TestCopyInstallAndPlainGitInstall TestAPluginInAFolderOfARepository
TestKilledDaemonLeavesNoDuplicates TestRexRestart TestUpdate
TestBrokenUpdateKeepsTheOldVersion TestBrokenInstallChangesNothing
TestBrokenPluginDoesNotAffectTheRest TestUserKeyBindingWins
TestSetupAsksTheServerAndKeepsTheUsersConfig TestSetupWithRexStopped
TestPluginInAPathWithSpaces TestAPluginThatBreaksTheConfigIsNamed
TestSeveralFilesAndOptions TestPluginWithNoManifest TestSyncAndARange
TestExamplePlugin
""".split()


def check(checkout):
    with tempfile.TemporaryDirectory(prefix="sr.", dir="/tmp") as root:
        cache = json.loads(subprocess.check_output(
            ["go", "env", "-json", "GOPATH", "GOCACHE", "GOMODCACHE"], cwd=checkout))
        env = dict(cache, HOME=root, TMPDIR=root, SHELL="/bin/zsh", ZDOTDIR=root,
                   PATH=os.environ["PATH"], GIT_ALLOW_PROTOCOL="file",
                   XDG_CONFIG_HOME=root + "/config", XDG_STATE_HOME=root + "/state",
                   XDG_DATA_HOME=root + "/data", SAURUS_HOME=root + "/saurus",
                   REXD_REX=str(Path(SAURUS).resolve(strict=True)))
        result = subprocess.run(
            ["go", "test", "-count=1", "-tags=e2e", "-json", "./e2e",
             "-run", "^(" + "|".join(CASES) + ")$"],
            cwd=checkout, env=env, text=True, stdout=subprocess.PIPE)
        passed = set()
        for line in result.stdout.splitlines():
            event = json.loads(line)
            if event["Action"] == "pass" and "Test" in event:
                passed.add(event["Test"])
            if event["Action"] == "output":
                print(event["Output"], end="")
        result.check_returncode()
        # go test exits successfully on missing or skipped tests, including
        # when rexd couldn't find the requested executable.
        missing = set(CASES) - passed
        if missing:
            raise SystemExit(f"Missing rexd tests: {sorted(missing)}")
        print(f"All {len(CASES)} rexd integration tests passed against Saurus.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("checkout", type=Path, help="Trusted local rexd source checkout")
    check(parser.parse_args().checkout)
