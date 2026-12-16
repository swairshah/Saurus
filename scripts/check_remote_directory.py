"""Measure desktop updates when one session changes on a busy Rex host."""

import argparse
import json
from pathlib import Path
from statistics import median
import time

from check_remote_latency import delayed
from check_session_traffic import Meter
from compare import REX, SAURUS, endpoint
from reverse import bridge


def check(helpers, count=40, repeats=3, rtt=.120):
    meter = Meter()
    with endpoint(REX) as lab, delayed(lab, rtt, meter=meter) as address:
        rows = [json.loads(lab("new", f"lab-{i}", "--json", "--shell=none", "--", "/bin/cat"))
                for i in range(count)]
        expected = {s["session_id"]: s["initial_windows"][0]["block_ids"][0] for s in rows}
        first, last = rows[0]["session_id"], rows[-1]["session_id"]
        for index, helper in enumerate(helpers):
            with bridge([helper, "-S", address, "--autostart=false"], lab.env) as (send, until):
                def snapshot(predicate):
                    result = until(lambda m: m["type"] == "state" and predicate(m["state"]["sessions"]))
                    sessions = result["state"]["sessions"]
                    for s in sessions:
                        if s["session_id"] in expected:
                            assert s["windows"][0]["focused_block_id"] == expected[s["session_id"]], s
                    return sessions

                send("saurus.subscribe")
                initial = snapshot(lambda s: len(s) == count)
                assert {s["session_id"] for s in initial} == set(expected)
                for operation in ("rename", "move", "create", "destroy"):
                    samples = []
                    if operation == "create":
                        created = []
                    for i in range(repeats):
                        time.sleep(3 * rtt)
                        label = f"edit-{index}-{i}"
                        before, start = meter.bytes, time.monotonic()
                        if operation == "rename":
                            send("session.set_label", session_id=first, label=label)
                            snapshot(lambda s: any(r["session_id"] == first and r["label"] == label for r in s))
                        elif operation == "move":
                            # Invoke from a second client and use a different target each time.
                            target = rows[1 + (index * repeats + i) % (count-2)]["session_id"]
                            lab("api", "call", "session.move", json.dumps(
                                dict(session_id=last, before_session_id=target)))
                            def moved(s):
                                ids = [r["session_id"] for r in s]
                                return ids.index(last) + 1 == ids.index(target)
                            snapshot(moved)
                        elif operation == "create":
                            options = dict(command=["/bin/cat"], login=False, shell="none")
                            layout = dict(block=dict(flavor="com.superlogical.terminal.shell", options=options))
                            new = send("session.create", label=f"extra-{i}", initial_windows=[dict(layout=layout)])
                            sid = new["session_id"]
                            created.append(sid)
                            expected[sid] = new["block_id"]
                            snapshot(lambda s: len(s) == len(expected) and any(r["session_id"] == sid for r in s))
                        else:
                            sid = created.pop()
                            send("session.destroy", session_id=sid)
                            expected.pop(sid)
                            snapshot(lambda s: len(s) == len(expected) and all(r["session_id"] != sid for r in s))
                        samples.append((round(1000 * (time.monotonic() - start)), meter.bytes - before))
                    duration, size = (median(values) for values in zip(*samples))
                    print(f"{Path(helper).name} {operation} median {duration} ms, {size} bytes, {samples}",
                          flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", help="Also measure a previous desktop helper")
    args = parser.parse_args()
    check([args.baseline, SAURUS] if args.baseline else [SAURUS])
