#!/usr/bin/env python3
"""Measure remote-control attribution in private Mac test profiles.

Requires a packaged Saurus build, the installed Rex client, PyObjC, Pillow
and Screen Recording permission. No action goes to a normal user window.
"""

import json
import time

import Quartz

from check_rex_desktop import desktop, wait_for
from check_tab_geometry import capture
from compare import REX, SAURUS, endpoint
from reverse import bridge


def bounds(image):
    """Locate dark text in the empty terminal just above the bottom edge."""
    center, bottom = image.width // 2, image.height
    area = image.crop((center - 350, bottom - 130, center + 350, bottom - 24)).convert("L")
    hits = [i for i, value in enumerate(area.tobytes()) if value < 155]
    if not hits:
        return None
    x = [i % area.width - 350 for i in hits]
    y = [i // area.width - 130 for i in hits]
    return min(x), min(y), max(x), max(y)


def measure(reference, server):
    name = "Rex" if reference else "Saurus"
    result = {}
    with endpoint(server) as lab:
        session = json.loads(lab("new", "Notices", "--json", "--shell=none", "--", "/bin/cat"))
        with desktop(lab, reference, fresh=reference, test_actions=reference) as client:
            wait_for("actions", lambda: json.loads(lab("-C", client, "actions", "--json")).get("actions"))

            def action(*args):
                lab("-C", client, "do", *args)

            def record(key):
                time.sleep(.35)
                rect = bounds(capture(lab.home, name))
                assert rect and rect[2] - rect[0] > 90, (key, rect)
                result[key] = rect

            action("client.appearance.switch_mode", "mode=light")
            time.sleep(.5)
            action("client.palette.toggle")
            record("palette")
            # The name is Saurus and the label is Runner. The notice uses
            # the label in preference to the name on both Mac clients.
            with bridge([SAURUS, "-S", lab.address, "--autostart=false"], lab.env) as (send, wait):
                send("saurus.subscribe", label="Runner", actions=[{"name": "client.sample", "title": "Sample"}])
                wait(lambda message: message["type"] == "state")
                reply = send("client.perform", client_id=client, action="client.palette.toggle", timeout_ms=3000)
                assert reply["performed_by"] == client
                record("named caller")
            assert result["named caller"][2] > result["palette"][2]
            action("pane.send_key", "key=b")
            record("send key")
            action("session.select", "session_id=" + session["session_id"])
            record("session")
            action("client.setting.interface.panes.density", "value=compact")
            record("compact setting")
            time.sleep(2.2)
            assert bounds(capture(lab.home, name)) is None, "Notice did not clear"
    print(name, result, flush=True)
    return result


if __name__ == "__main__":
    if not Quartz.CGPreflightScreenCaptureAccess():
        raise SystemExit("This comparison needs Screen Recording access on a Retina display.")
    expected = measure(True, REX)
    for server in (REX, SAURUS):
        current = measure(False, server)
        for key, rect in expected.items():
            assert all(abs(a - b) <= 2 for a, b in zip(current[key], rect)), (key, current[key], rect)
    print("Caller labels, actions and compact placement matched within one point on both servers.")
