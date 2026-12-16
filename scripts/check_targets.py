#!/usr/bin/env python3
"""Compare named, numbered and contextual pane selection on private servers."""
import json
from compare import endpoint, REX, SAURUS
from reverse import bridge


def setup(lab):
    def program(marker):
        return ["--shell=none", "--", "/bin/sh", "-c", f"printf {marker}; exec /bin/cat"]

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


def inspect(server):
    with endpoint(server) as lab:
        ids = setup(lab)
        with bridge([SAURUS, "-S", lab.address, "--autostart=false"], lab.env, raw=True) as (send, read):
            return matrix(send, read, ids)


if __name__ == "__main__":
    original, local = inspect(REX), inspect(SAURUS)
    diff = [k for k in original.keys() | local.keys() if original.get(k) != local.get(k)]
    for k in sorted(diff)[:3]:
        print(k, str(original.get(k))[:400], str(local.get(k))[:400])
    assert not diff, len(diff)
    print(len(local), "target resolution and completion comparisons matched.")
