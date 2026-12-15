"""Drive a private AppKit window. Check the resulting order with a new client."""

import json
import os
from pathlib import Path
import subprocess
from compare import endpoint, ROOT, SAURUS, REX


def check(server):
    with endpoint(server) as lab:
        for name in ["one", "two", "three"]:
            lab("new", name, "--shell=none", "--", "/bin/cat")
        for name in ["logs", "test"]:
            lab("window", "new", name, "-s", "one", "--shell=none", "--", "/bin/cat")

        def state():
            return json.loads(lab("session", "inspect", "one", "--json"))

        initial = [w["window_id"] for w in state()["windows"]]
        env = dict(
            lab.env,
            SAURUS_REORDER_LAB="1",
            SAURUS_TEST_HELPER=str(Path(SAURUS).resolve()),
            SAURUS_REORDER_ADDRESS=lab.address,
        )
        if os.getenv("SAURUS_REORDER_RENDER"):
            env["SAURUS_REORDER_RENDER"] = os.environ["SAURUS_REORDER_RENDER"]
        run = subprocess.run(
            ["swift", "test", "--skip-build", "--filter", "desktopReorder"],
            env=env,
            cwd=ROOT,
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            timeout=50,
        )
        assert run.returncode == 0 and "desktopReorder() passed" in run.stdout, (
            run.stdout[-1700:]
        )
        assert [s["label"] for s in json.loads(lab("ls", "--json"))["sessions"]] == [
            "two",
            "one",
            "three",
        ]
        final = state()
        assert [w["window_id"] for w in final["windows"]] == initial[::-1]
        assert final["active_window_id"] == initial[-1]
        print(
            f"{Path(server).name} persisted native group and tab drags without changing the focused terminal."
        )


def check_long(server):
    with endpoint(server) as lab:
        for name in ["start", "end"]:
            lab("new", name, "--shell=none", "--", "/bin/cat")
        for i in range(1, 22):
            lab(
                "window",
                "new",
                f"task-{i:02d}",
                "-s",
                "start",
                "--shell=none",
                "--",
                "/bin/cat",
            )

        def state(session):
            return json.loads(lab("session", "inspect", session, "--json"))

        def order(session):
            return [w["window_id"] for w in state(session)["windows"]]

        before = order("start")
        end = order("end")
        env = dict(
            lab.env,
            SAURUS_LONG_REORDER_LAB="1",
            SAURUS_TEST_HELPER=str(Path(SAURUS).resolve()),
            SAURUS_REORDER_ADDRESS=lab.address,
        )
        if os.getenv("SAURUS_REORDER_RENDER"):
            env["SAURUS_REORDER_RENDER"] = os.environ["SAURUS_REORDER_RENDER"]
        run = subprocess.run(
            ["swift", "test", "--skip-build", "--filter", "scrollingSidebarReorder"],
            env=env,
            cwd=ROOT,
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            timeout=50,
        )
        assert (
            run.returncode == 0 and "scrollingSidebarReorder() passed" in run.stdout
        ), run.stdout[-2000:]
        assert (
            order("start") == [before[1], before[0], *before[2:]]
            and order("end") == end
        )
        assert state("start")["active_window_id"] == before[0]
        print(
            f"{Path(server).name} kept the selected tab while dragging to both ends of a 23-tab list."
        )


if __name__ == "__main__":
    for binary in (SAURUS, REX):
        check(binary)
        check_long(binary)
