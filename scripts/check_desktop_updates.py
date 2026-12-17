"""Compare complete and incremental desktop views of the same live sessions."""
from contextlib import ExitStack
import json
from pathlib import Path
import time

from compare import endpoint, REX, SAURUS
from reverse import bridge


def size(frame):
    return len(json.dumps(frame, separators=(",", ":")).encode())


class Directory:
    def __init__(self, stack, lab, incremental):
        self.send, self.until = stack.enter_context(
            bridge([SAURUS, "-S", lab.address, "--autostart=false"], lab.env))
        self.incremental = incremental
        self.bytes = 0
        self.sessions = {}
        self.config = None
        self.revision = None

    def subscribe(self):
        self.send("saurus.subscribe", state_deltas=self.incremental)
        self.revision = None
        self.sessions.clear()
        self.config = None
        return self.receive()

    def receive(self, label=None):
        while True:
            message = self.until(lambda m: m["type"] == "state")
            self.bytes += size(message)
            state = message["state"]
            assert message.get("state_base") == self.revision
            if self.incremental:
                self.revision = (self.revision or 0) + 1
                assert message["state_revision"] == self.revision
            else:
                assert "state_revision" not in message
            if not self.incremental or self.revision == 1:
                assert "config" in message
                assert all(isinstance(row, dict) for row in state["sessions"])
            self.config = message.get("config", self.config)
            rows = [self.sessions[row] if isinstance(row, str) else row for row in state["sessions"]]
            self.sessions = {s["session_id"]: s for s in rows}
            assert len(self.sessions) == len(rows)
            if label is None or any(
                b.get("label") == label for s in rows for w in s["windows"]
                for layer in w["layers"] for b in layer["blocks"]
            ):
                return dict(state, sessions=rows), self.config


def compare(server):
    with ExitStack() as stack:
        lab = stack.enter_context(endpoint(server))
        sessions = [
            json.loads(lab("new", f"Session{i}", "--json", "--shell=none", "--", "/bin/cat"))
            for i in range(24)
        ]
        # Let process discovery settle before comparing independent readers.
        time.sleep(.6)
        complete = Directory(stack, lab, False)
        updates = Directory(stack, lab, True)
        initial = complete.subscribe()
        assert len(initial[0]["sessions"]) == len(sessions)
        assert updates.subscribe() == initial

        def change(i):
            row = sessions[(i * 7) % len(sessions)]
            label = f"Pane-{i:02}"
            lab("block", "rename", row["initial_windows"][0]["block_ids"][0], label)
            assert updates.receive(label) == complete.receive(label), i

        change(0)
        updates.bytes = complete.bytes = 0
        for i in range(1, 21):
            change(i)
        print(f"{Path(server).name}: 20 matching updates, {complete.bytes:,} full and "
              f"{updates.bytes:,} incremental JSON bytes")
        assert updates.bytes < complete.bytes // 4
        # Reconnecting to a running server cannot depend on the prior cache.
        fresh = Directory(stack, lab, True)
        full, config = fresh.subscribe()
        assert full["sessions"] == list(updates.sessions.values()) and config == updates.config


if __name__ == "__main__":
    compare(SAURUS)
    compare(REX)
