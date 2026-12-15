"""Check principal focus history through dedicated control connections."""
from compare import endpoint, SAURUS, REX
from reverse import bridge
import json


def test(server):
    with endpoint(server) as lab:
        lab("new", "history", "--shell=none", "--", "/bin/cat")
        sid = json.loads(lab("ls", "--json"))["sessions"][0]["session_id"]
        for _ in range(2):
            lab("split", "-s", sid, "--shell=none", "--", "/bin/cat")
        blocks = json.loads(lab("block", "ls", "-s", sid, "--json"))["blocks"]
        ids = [b["block_id"] for b in blocks]
        result = []
        with bridge([SAURUS, "-S", lab.address, "--autostart=false"], lab.env, raw=True) as (send, _):
            def previous(**options):
                step = send("focus_history.reverse", **options)
                if not step["reversed"]:
                    assert step == {"reversed":False}
                    result.append(None)
                    return 0
                assert step["session_id"] == sid
                result.append((ids.index(step["block_id"]), step["cursor"]))
                return step["cursor"]

            previous()
            send.finish(send.start("focus_history.reverse", session_id=sid), "conflict")
            view = send("session.attach", session_id=sid)["view"]
            window = view["windows"][0]["window_id"]
            previous(cursor=previous())
            for i in (0, 1, 2, 0, 2):
                send("session.focus_block", session_id=sid, block_id=ids[i])
            send.finish(send.start("focus_history.reverse", cursor=-1), "bad_request")
            previous(session_id=sid, not_session_id=sid)
            previous(window_id=window, not_window_id=window)
            previous(not_session_id=sid)
            cursor = previous(session_id=sid, window_id=window)
            cursor = previous(cursor=cursor)
            previous(cursor=cursor)
            previous()
            previous()
            previous()
            send("block.close", session_id=sid, block_id=ids[2])
            previous()
        return result


if __name__ == "__main__":
    original = test(REX)
    actual = test(SAURUS)
    assert original == actual, (original, actual)
    assert actual[:3] == [(1, 1), (2, 2), None]
    print("Focus history matched across connections, cursor steps, filters, failures and closure.")
