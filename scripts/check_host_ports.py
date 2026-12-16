"""Use only loopback TLS listeners and private Saurus and Rex sockets."""
import json
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory

from compare import ROOT, REX, SAURUS, endpoint


def check(server, binary):
    with endpoint(server) as lab:
        lab("new", "TLS", "--shell=none", "--", "/bin/cat")
        session = json.loads(lab("session", "inspect", "TLS", "--json"))
        env = dict(lab.env, SAURUS_TEST_TLS_SOCKET=lab.address.removeprefix("unix://"),
                   SAURUS_TEST_TLS_SESSION=session["session_id"],
                   SAURUS_TEST_TLS_BLOCK=session["windows"][0]["focused_block_id"])
        probe = subprocess.run([binary, "-test.run=^TestHostPortAttachment$",
                                "-test.timeout=15s", "-test.v"], env=env, cwd=lab.home,
                               stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=20, text=True)
        assert not probe.returncode and "--- PASS: TestHostPortAttachment" in probe.stdout, probe.stdout[-800:]
        print(f"{Path(server).name} attached control and terminal data over TLS on 7297 with another service on 443.")


if __name__ == "__main__":
    with TemporaryDirectory(prefix="saurus-tls.") as directory:
        binary = Path(directory) / "host-port-check"
        subprocess.run(["go", "test", "-tags", "ghostty", "-c", "-o", binary],
                       cwd=ROOT / "server", check=True)
        for server in (SAURUS, REX):
            check(server, binary)
