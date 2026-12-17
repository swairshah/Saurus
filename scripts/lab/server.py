"""Binary locations and a disposable, isolated server for the checks."""

from contextlib import contextmanager
from pathlib import Path
from tempfile import TemporaryDirectory
import os
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parents[2]
REX = os.environ.get("REX_CLI", "/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex")
SAURUS = os.environ.get("SAURUS_CLI", str(ROOT / "dist/saurus"))

# The automake convention. scripts/verify.py reports it as a skip, not a pass.
SKIP_STATUS = 77


def skip(reason):
    """Stop this check as skipped: one ``SKIP: reason`` line and exit status 77."""
    print(f"SKIP: {reason}", flush=True)
    raise SystemExit(SKIP_STATUS)


def rex_available():
    return os.access(REX, os.X_OK)


def require_rex():
    """Return the Rex CLI path, or skip the check when it is not installed."""
    if not rex_available():
        skip(f"the Rex CLI is not executable at {REX} (set REX_CLI)")
    return REX


_announced = False


def default_client(exe):
    """Rex when it is installed or is the server under test, otherwise the Saurus CLI."""
    global _announced
    if exe == REX or rex_available():
        return REX
    if not _announced:
        _announced = True
        print(f"lab: no Rex CLI at {REX}; driving the server with {SAURUS}", file=sys.stderr, flush=True)
    return SAURUS


def scrubbed_env(home, config, sock):
    """The caller's environment without Rex, Saurus or XDG settings, rooted at ``home``."""
    tmp = str(home)
    env = {k: v for k, v in os.environ.items() if not k.startswith(("REX_", "SAURUS_", "XDG_"))}
    env.update(HOME=tmp, SHELL='/bin/zsh', ZDOTDIR=tmp, XDG_CONFIG_HOME=tmp, XDG_STATE_HOME=tmp, XDG_DATA_HOME=tmp,
               SAURUS_HOME=tmp, SAURUS_CONFIG=str(config), SAURUS_SOCKET=str(sock), REX_CONFIG=str(config))
    return env


@contextmanager
def endpoint(exe, client=None):
    """Run ``exe server run`` in a temporary home and yield a CLI ``request`` callable.

    ``client`` is the CLI binary that ``request`` executes. By default that is
    the Rex CLI for every server, Saurus included, which is what the
    compatibility checks rely on. Pass ``client=SAURUS`` to drive a Saurus
    server with its own CLI.

    Without Rex installed the default falls back to the Saurus CLI for a
    Saurus server and says so once on stderr, so the checks that guard their
    Rex half keep running. A Rex server, or an explicit Rex client, skips the
    check with status 77 instead of dying with FileNotFoundError.
    """
    if client is None:
        client = default_client(exe)
    if REX in (exe, client):
        require_rex()
    with TemporaryDirectory(prefix="saurus-compare.", dir="/tmp") as tmp:
        home = Path(tmp)
        sock = home / "server.sock"
        address = "unix://" + str(sock)
        config = home / "init.lua"
        config.touch()
        (home / ".zprofile").write_text("export SAURUS_LAB_LOGIN=yes\n")
        # A shell can outlive the server long enough to recreate .zsh_history
        # while TemporaryDirectory is removing this disposable home.
        (home / ".zshrc").write_text("unset HISTFILE\nSAVEHIST=0\nexport SAURUS_LAB_INTERACTIVE=yes\n")
        env = scrubbed_env(home, config, sock)
        command = [exe, "server", "run", "--listen", address, "--state-dir", str(home / "state"),
                   "--restore=false", "--config", str(config)]
        log = home / "server.log"
        with log.open("wb") as stream:
            proc = subprocess.Popen(command, env=env, cwd=tmp, stdout=stream, stderr=stream)
        try:
            for _ in range(100):
                if proc.poll() is not None:
                    raise RuntimeError(log.read_text(errors="replace")[-4096:])
                if sock.is_socket():
                    break
                time.sleep(0.05)
            else:
                raise TimeoutError("test socket did not appear")

            def request(*argv):
                result = subprocess.run([client, "-S", address, "--autostart=false", "--timeout=3s", *argv],
                                        cwd=tmp, env=env, capture_output=True, timeout=6, check=False)
                if result.returncode:
                    raise ValueError(result.stderr.decode().strip()[:350])
                return result.stdout.decode()

            request.address = address
            request.env = env
            request.home = home
            request.client = client
            yield request
        finally:
            proc.terminate()
            try:
                proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait(timeout=5)
