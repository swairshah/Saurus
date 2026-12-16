#!/usr/bin/env python3
"""Compare named, numbered and contextual pane selection on private servers."""
import json
import subprocess
import sys
import time

from check_input import COLLECT
from compare import endpoint, REX, SAURUS
from reverse import bridge


def setup(lab):
    def program(marker):
        code = "import os, sys\nos.write(1, sys.argv[2].encode())\n" + COLLECT
        return ["--shell=none", "--", sys.executable, "-c", code, str(lab.home / marker), marker]

    alpha = json.loads(lab("new", "alpha", "--json", *program("one")))
    first = alpha["initial_windows"][0]
    second = json.loads(lab("window", "new", "second", "-s", alpha["session_id"],
                            "--json", *program("two")))
    beta = json.loads(lab("new", "beta", "--json", *program("three")))
    other = beta["initial_windows"][0]
    ids = {"a": alpha["session_id"], "b": beta["session_id"]}
    with bridge([SAURUS, "-S", lab.address, "--autostart=false"], lab.env, raw=True) as (send, _):
        layers = {}
        for sid in ids.values():
            view = send("session.attach", session_id=sid)["view"]
            for window in view["windows"]:
                layers[window["window_id"]] = window["layers"][0]["layer_id"]
        for i, (w, session, label) in enumerate(((first, "a", "first"), (second, "a", "second"),
                                                  (other, "b", "other")), 1):
            sid, wid, bid = ids[session], w["window_id"], w["block_ids"][0]
            ids[f"w{i}"], ids[f"p{i}"], ids[f"l{i}"] = wid, bid, layers[wid]
            send("session.set_window_label", session_id=sid, window_id=wid, label=label)
            send("session.set_block_label", session_id=sid, block_id=bid, label="shared")
        send("session.focus_window", session_id=ids["a"], window_id=ids["w2"])
    return ids


def completions(payload):
    # Check the ordering of real suffixes first. UUIDs randomize their order
    # across runs, so compare those entries by identity separately.
    items = payload["completions"]
    groups = {}
    labels = []
    for item in items:
        if item["form"] != "id":
            labels.append(item)
            continue
        target = item["target"]
        kind = target["kind"]
        key = target[kind + "_id"]
        assert item["value"] == key[-6:]
        groups.setdefault(kind, {})[key] = target
    for group in groups.values():
        assert list(group) == sorted(group, key=lambda k: k[-6:])
    return labels, groups


def matrix(send, read, ids):
    def normalize(obj):
        text = json.dumps(obj)
        for name, key in ids.items():
            text = text.replace(key, "@" + name)
        return json.loads(text)

    out = {}
    queries = ["", "*", "1", "2", "3", "0", "01", "-1", "first", "second", "other",
               "alpha", "beta", "shared", "missing", "  SHARED ", "ALPHA", *ids.values()]
    contexts = ["", "a", "b", "p1", "p3", "bad"]
    scopes = ["", "alpha", "beta", "/2", "/first", "/other", "/1", "alpha/first", "alpha/1", "alpha/2"]
    extra = ["x", "{a}", "{w1}", "{p1}", "/second", "/3", "alpha/0", "alpha/01",
             "alpha/other", "beta/{w2}", "/zzz", "alpha/{w1}", "/shared", "alpha/{p1}"]
    for kinds in ("block", "window", "session", "session,window,block", "window,block", "block,window"):
        for scope in scopes + extra:
            for ctx in contexts if scope in scopes else [""]:
                session, _, win = scope.format(**ids).partition("/")
                opts = {"kinds": kinds.split(",")}
                if session or win:
                    opts["scope"] = {k: v for k, v in (("session", session), ("window", win)) if v}
                if ctx:
                    field = "session_id" if ctx in ("a", "b") else "block_id"
                    opts["context"] = {field: ids.get(ctx, "bad")}
                key = (kinds, scope, ctx)
                token = send.start("target.resolve", queries=queries, **opts)
                response = read(lambda m: m.get("type") == "response" and m.get("id") == token)
                if "error" in response:
                    out[key] = response["error"]
                    continue
                rows = response["payload"]["results"]
                assert [row["query"] for row in rows] == queries
                for row in normalize(rows):
                    out[key + (row["query"],)] = row
                if ctx in ("", "p1"):
                    for prefix in ("", " SHA ", "no-match"):
                        data = send("target.complete", prefix=prefix, **opts)
                        out[key + ("complete", prefix)] = normalize(completions(data))
    for name, kind in (("a", "session"), ("w2", "window"), ("p3", "block")):
        key = ids[name]
        qs = [key[-6:].upper(), key[-7:]]
        for row in send("target.resolve", kinds=[kind], queries=qs)["results"]:
            assert row["target"][kind + "_id"] == key
    return out


def cli_checks(lab, ids):
    def run(cli, *args, local=False):
        env = dict(lab.env, SAURUS_BLOCK=ids["p1"], REX_BLOCK=ids["p1"])
        server = [] if local else ["-S", lab.address]
        return subprocess.run([cli, *server, "--autostart=false", *args], cwd=lab.home,
                              env=env, capture_output=True, text=True, timeout=5)

    cases = {
        "-s alpha": "two", "-w 2": "two", "-s alpha -w 1": "one", "-w first": "one",
        "-s alpha -w first -b shared": "one", "-s alpha -w 2 -b shared": "two",
        "-s {p1}": "two", "-w {w1}": "one", "-w other -b shared": "three",
        "-b {p2} -w 2": "two", "-b {p3}": "three",
    }
    for selection in ("", "-w 1", "-b shared", "-s alpha -b shared", "-s alpha -w first -b {p2}",
                      "-s alpha -b {p3}", "-s {w1}", "-s beta -w first", "-s alpha -w 9",
                      "-w {w3} -b {p1}", "-b 2", "-b missing"):
        cases[selection] = 3
    for invalid in ("extra", "--format invalid", "--unwrap=no", "--no-such-flag"):
        cases[invalid] = 2
    for selection, expected in cases.items():
        args = selection.format(**ids).split()
        a, b = (run(cli, "capture", *args) for cli in (REX, SAURUS))
        if isinstance(expected, int):
            assert a.returncode == b.returncode == expected and not a.stdout and not b.stdout, (args, a, b)
            assert a.stderr.replace("rex capture", "saurus capture") == b.stderr, (args, a.stderr, b.stderr)
        else:
            assert a.returncode == b.returncode == 0 and a.stdout == b.stdout == expected + "\n", (args, a, b)
    for selection, want in (([], "one"), (["-w", "2"], "two"), (["-s", "beta"], "three")):
        result = run(SAURUS, "capture", *selection, local=True)
        assert result.returncode == 0 and result.stdout == want + "\n", result

    for cli in (REX, SAURUS):
        def block(command, *options):
            return run(cli, "block", command, "-s", "alpha", "-w", "1", *options)

        wrong = ids["p2"]
        for command, options in (("focus", [wrong]), ("inspect", [wrong, "--json"]),
                                 ("rename", [wrong, "unexpected"]), ("call", ["format", "-b", wrong])):
            bad = block(command, *options)
            assert bad.returncode == 3 and not bad.stdout, bad
        assert run(cli, "capture", "-s", "alpha").stdout == "two\n"
        assert block("focus", "shared").returncode == 0
        assert run(cli, "capture", "-s", "alpha").stdout == "one\n"
        assert block("rename", "shared", "changed").returncode == 0
        data = json.loads(block("inspect", "changed", "--json").stdout)
        assert data["session_id"] == ids["a"] and data["block"]["block_id"] == ids["p1"]
        assert json.loads(block("call", "format", "-b", "changed").stdout)["content"] == "one"
        assert block("rename", "changed", "shared").returncode == 0
        assert run(cli, "block", "focus", "-s", "alpha", "-w", "2", "shared").returncode == 0

    # A successful return from send alone cannot tell us which pane got the bytes.
    for cli in (REX, SAURUS):
        for cmd, text in (("send", "hello"), ("send-key", "a")):
            ok = run(cli, cmd, "-s", "alpha", "-w", "2", "-b", "shared", text)
            assert ok.returncode == 0 and not ok.stdout, ok
            for args in (["-w", "first", "-b", ids["p2"]], ["-b", "shared"]):
                bad = run(cli, cmd, *args, "x")
                assert bad.returncode == 3, bad
        for pane in ("p1", "p2", "p3"):
            assert run(cli, "send", "-b", ids[pane], "!").returncode == 0
    for name, want in (("one", "!!"), ("two", "helloa!helloa!"), ("three", "!!")):
        path = lab.home / name
        for _ in range(150):
            if path.exists() and path.read_text().count("!") >= 2:
                break
            time.sleep(.01)
        assert path.read_text() == want, (name, path.read_bytes())


def inspect(server):
    with endpoint(server) as lab:
        ids = setup(lab)
        with bridge([SAURUS, "-S", lab.address, "--autostart=false"], lab.env, raw=True) as (send, read):
            results = matrix(send, read, ids)
        cli_checks(lab, ids)
        return results


if __name__ == "__main__":
    original, local = inspect(REX), inspect(SAURUS)
    diff = [k for k in original.keys() | local.keys() if original.get(k) != local.get(k)]
    for k in sorted(diff)[:3]:
        print(k, str(original.get(k))[:400], str(local.get(k))[:400])
    assert not diff, len(diff)
    print(len(local), "target resolution and completion comparisons matched.")
    print("Capture selection, ambiguity diagnostics and delivered input passed on both servers.")
