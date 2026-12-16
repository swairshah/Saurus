"""Compare declared response schemas and sample live operations in private sessions."""

import json
from pathlib import Path
import os
import time
from compare import SAURUS, REX, endpoint
from check_catalog import structure
from reverse import bridge


def output_schemas(executable):
    with endpoint(executable) as lab:
        catalog = json.loads(lab("api", "call", "help.all", "{}"))
    methods = catalog["methods"] + [
        m for group in catalog["block_types"] for m in group["methods"]
    ]
    return {m["invoke"]["method"]: m.get("output_schema", {}) for m in methods}


def issues(value, spec, path, extras, layout=None):
    if not isinstance(spec, dict):
        return
    if spec.get("$anchor") == "view-layout-node":
        layout = spec
    if spec.get("$ref") == "#view-layout-node":
        assert layout is not None
        spec = layout
    kind = {
        dict: "object",
        list: "array",
        int: "integer",
        float: "number",
        bool: "boolean",
        str: "string",
        type(None): "null",
    }[type(value)]
    types = spec.get("type", [])
    if isinstance(types, str):
        types = [types]
    if types and kind not in types and not (kind == "integer" and "number" in types):
        yield path + " has " + kind + ", expected " + "/".join(types)
    if "enum" in spec and value not in spec["enum"]:
        yield path + " outside enum"
    if kind in ("integer", "number"):
        if value < spec.get("minimum", value) or value > spec.get("maximum", value):
            yield path + " outside range"
    if isinstance(value, list):
        if not spec.get("minItems", 0) <= len(value) <= spec.get("maxItems", len(value)):
            yield path + " wrong length"
        for item in value:
            yield from issues(item, spec.get("items"), path + "[]", extras, layout)
    if isinstance(value, dict):
        properties = spec.get("properties", {})
        for key in spec.get("required", []):
            if key not in value:
                yield path + "." + key + " missing"
        for key, field in value.items():
            if key in properties:
                yield from issues(field, properties[key], path + "." + key, extras, layout)
            elif spec.get("additionalProperties") is False:
                extras.add(path + "." + key)
            elif isinstance(spec.get("additionalProperties"), dict):
                yield from issues(field, spec["additionalProperties"], path + "." + key, extras, layout)


def inspect(executable, schemas, advertised):
    values = {}
    with endpoint(executable) as lab:
        lab("new", "example", "--shell=none", "--", "/bin/cat")
        cmd = [SAURUS, "-S", lab.address, "--autostart=false"]
        with bridge(cmd, lab.env, raw=True) as (send, _):

            def verify(method, **args):
                values[method] = send(method, **args)
                return values[method]

            sid = verify("session.list")["sessions"][0]["session_id"]
            attached = verify("session.attach", session_id=sid)
            first = attached["view"]["windows"][0]
            bid = first["focused_block_id"]
            verify("session.attach_all", event_scope="all")
            verify("session.bootstrap", event_scope="all", preferred_session_id=sid)
            for name in ["session.view", "session.list_blocks", "session.list_clients"]:
                verify(name, session_id=sid)
            verify("session.describe_block", session_id=sid, block_id=bid)
            for name in [
                "server.version",
                "server.status",
                "server.whoami",
                "block_creator.list",
                "client.list",
                "hosts.list",
            ]:
                verify(name)
            for method in [
                "size",
                "format",
                "title",
                "pwd",
                "process",
                "modes",
                "ports",
                "program_status",
                "program_resume_records",
                "input_mode",
                "list_dir",
            ]:
                args = {"path": str(lab.home)} if method == "list_dir" else {}
                result = send(
                    "block.method",
                    session_id=sid,
                    block_id=bid,
                    method=method,
                    args=args,
                )
                values["com.superlogical.terminal." + method] = result

            # Mutate only the test session, after collecting its initial state.
            lab("window", "new", "other", "-s", sid, "--shell=none", "--", "/bin/cat")
            second = next(w for w in send("session.view", session_id=sid)["windows"]
                          if w["window_id"] != first["window_id"])

            def session(method, **args):
                return verify("session." + method, session_id=sid, **args)

            def block(creator, key, method, **args):
                reply = send("block.method", session_id=sid, block_id=key, method=method, args=args)
                values["com.superlogical." + creator + "." + method] = reply
                return reply

            verify("client.inspect", client_id=attached["client_id"])
            verify("client.set_label", label="test client")
            verify("client.keymap")
            verify("target.resolve", kinds=["session"], queries=["example"])
            verify("target.complete", kinds=["session"], prefix="exa")
            session("focus_window", window_id=first["window_id"])
            session("set_window_label", window_id=first["window_id"], label="main")
            session("focus_next_window", wrap=True)
            session("focus_previous_window", wrap=True)
            session("focus_block", block_id=bid)
            session("own_block", block_ids=[bid], mode="request")
            session("set_block_label", block_id=bid, label="program")
            session("set_label", label="changed")
            verify("focus_history.reverse", session_id=sid)
            assert block("terminal", bid, "input", parts=[{"text": "abcd"}])["bytes_written"] == 4
            assert block("terminal", bid, "write", data="done\n")["bytes_written"] == 5
            block("terminal", bid, "resize", columns=91, rows=24, cell_width_px=8, cell_height_px=16)
            block("terminal", bid, "clear")
            block("terminal", bid, "reset")
            session("disown_block", block_ids=[bid])
            session("close_window", window_id=second["window_id"])
            detached = session("new_block", flavor="com.superlogical.onboarding.onboarding")["block_id"]
            block("onboarding", detached, "state")
            block("onboarding", detached, "set_step", step="fonts")
            assert verify("block.close", session_id=sid, block_id=detached)["block_id"] == detached
            session("detach")
    failures, extra = set(), set()
    for key, value in values.items():
        assert structure(advertised[key]) == structure(schemas[key]), key
        failures.update(issues(value, schemas[key], key, extra))
    return failures, extra, set(values)


def session_mutations(executable, schemas, advertised):
    """Check replies and the resulting workspace with a second read after every edit."""
    seen = set()
    leaf = {"block": {"flavor": "com.superlogical.onboarding.onboarding"}}
    nested = {"split": {"direction": "vertical", "ratio": 0.4, "before": leaf, "after": leaf}}
    with endpoint(executable) as lab, bridge(
        [SAURUS, "-S", lab.address, "--autostart=false"], lab.env, raw=True
    ) as (send, _):

        def request(method, **args):
            name = "session." + method
            value = send(name, **args)
            if name not in seen:
                assert structure(advertised[name]) == structure(schemas[name]), name
                seen.add(name)
            extras = set()
            failures = list(issues(value, schemas[name], name, extras))
            assert not failures and not extras, (name, failures, extras)
            return value

        initial = request("create", label="source", initial_windows=[{"layout": leaf}] * 2)
        sid = initial["session_id"]
        first, second = initial["initial_windows"]
        assert [first["revision"], second["revision"]] == [1, 2]
        wid = first["window_id"]
        a = first["block_ids"][0]
        dst = request("create", label="destination", initial_windows=[{"layout": leaf}])["session_id"]
        request("attach", session_id=sid)
        request("attach", session_id=dst)
        assert request("move", session_id=sid) == {}
        assert [s["session_id"] for s in request("list")["sessions"]] == [dst, sid]
        assert request("move", session_id=sid, before_session_id=dst) == {}
        assert [s["session_id"] for s in request("list")["sessions"]] == [sid, dst]
        view = request("view", session_id=sid)
        revision = 2
        assert view["revision"] == revision and view["active_window_id"] == second["window_id"]

        def change(method, *, delta=1, **args):
            nonlocal revision, view
            result = request(method, session_id=sid, **args)
            view = request("view", session_id=sid)
            revision += delta
            assert result["revision"] == view["revision"] == revision, (method, result, revision)
            return result

        def layers(focus):
            assert view["active_window_id"] == wid
            w = next(w for w in view["windows"] if w["window_id"] == wid)
            assert w["focused_block_id"] == focus, (revision, focus, w["focused_block_id"])
            return w["layers"]

        change("focus_window", window_id=wid)
        change("focus_window", window_id=wid, delta=0)
        change("focus_direction", direction="left", delta=0)
        result = change("new_split", anchor_id=a, direction="horizontal", side="after",
                        ratio=0.61, layout=nested, focus=False)
        b, c = result["block_ids"]
        root = layers(a)[0]["layout"]["split"]
        branch = root["after"]["split"]
        assert result["anchor_id"] == root["before"]["block_id"] == a
        assert [branch["before"]["block_id"], branch["after"]["block_id"]] == [b, c]
        assert result["split_ids"] == [root["split_id"], branch["split_id"]]
        change("focus_next_pane")
        layers(b)
        change("focus_previous_pane")
        layers(a)
        change("focus_direction", direction="right")
        border = dict(direction="horizontal", before_block_id=a, after_block_id=b, ratio=0.54)
        change("resize_pane", **border)
        change("resize_pane", delta=0, **border)
        assert layers(b)[0]["layout"]["split"]["ratio"] == 0.54
        for zoom in (True, False):
            result = change("zoom_block", block_id=b)
            assert result["block_id"] == b and result["zoomed"] is zoom
        change("swap_blocks", block_id=a, other_block_id=c)
        assert layers(b)[0]["layout"]["split"]["before"]["block_id"] == c
        move = dict(block_id=b, anchor_block_id=c, side="before", direction="vertical")
        result = change("move_block", ratio=0.5, **move)
        assert result["removed_split_id"] == branch["split_id"]
        assert result["created_split_id"] == layers(b)[0]["layout"]["split"]["before"]["split"]["split_id"]
        change("detach_block", block_id=b)
        layers(a)
        result = change("move_block", ratio=0.47, **move)
        assert "removed_split_id" not in result
        assert result["created_split_id"] == layers(a)[0]["layout"]["split"]["before"]["split"]["split_id"]
        bounds = dict(x=0.24, y=0.3, w=0.6, h=0.5)
        floated = change("float_block", block_id=b, bounds=bounds)["layer_id"]
        assert layers(a)[-1]["bounds"] == list(bounds.values())
        result = change("new_layer", window_id=wid, layout=leaf, bounds=[0.2, 0.1, 0.4, 0.6], focus=True)
        front = result["block_ids"][0]
        key = result["layer_id"]
        assert layers(front)[-1]["layer_id"] == key
        size = dict(x=0.13, y=0.21, w=0.05, h=0.07)
        change("resize_layer", layer_id=key, bounds=size)
        assert layers(front)[-1]["bounds"] == list(size.values())
        change("lower_layer", layer_id=key, relative_layer_id=floated)
        assert [l["layer_id"] for l in layers(front)[1:]] == [key, floated]
        change("raise_layer", layer_id=key)
        assert layers(front)[-1]["layer_id"] == key
        change("set_layer_state", layer_id=key, state="minimized")
        assert layers(a)[-1]["state"] == "minimized"
        change("close_layer", layer_id=key)
        assert layers(a)[-1]["layer_id"] == floated
        new = change("new_window", layout=leaf, focus=False)["window_id"]
        layers(a)
        change("move_window", window_id=new, before_window_id=wid)
        assert view["windows"][0]["window_id"] == new
        result = change("transfer_window", window_id=new, to_session_id=dst)
        dest = request("view", session_id=dst)
        assert result["to_revision"] == dest["revision"] == 2
        assert [w["window_id"] for w in view["windows"]] == [wid, second["window_id"]]
        assert dest["windows"][-1]["window_id"] == new
        assert request("destroy", session_id=sid) == {}
        assert [s["session_id"] for s in request("list")["sessions"]] == [dst]
    return seen


def osc_metadata(executable, schemas):
    with endpoint(executable) as lab:
        command = r"printf '\033]0;Test title\007\033]7;file://localhost/tmp\007'; cat"
        lab("new", "meta", "--shell=none", "--", "/bin/sh", "-c", command)
        cmd = [SAURUS, "-S", lab.address, "--autostart=false"]
        with bridge(cmd, lab.env, raw=True) as (send, _):
            sid = send("session.list")["sessions"][0]["session_id"]
            bid = send("session.attach", session_id=sid)["view"]["windows"][0][
                "focused_block_id"
            ]
            send("session.own_block", session_id=sid, block_ids=[bid], mode="request")

            def read(name):
                value = send(
                    "block.method", session_id=sid, block_id=bid, method=name, args={}
                )
                extras = set()
                spec = schemas["com.superlogical.terminal." + name]
                assert not list(issues(value, spec, name, extras)) and not extras, (
                    name,
                    extras,
                )
                return value

            for _ in range(100):
                if read("pwd").get("pwd"):
                    break
                time.sleep(0.03)
            title, pwd = read("title"), read("pwd")
            child = read("process")["child"]
            assert child["user_id"] == os.geteuid()
            assert (
                title["title"] == "Test title" and pwd["pwd"] == "file://localhost/tmp"
            )
            assert (
                title["owner"] == pwd["owner"] and pwd["owner"]["pid"] == child["pid"]
            )
            assert pwd["owner"]["name"]
            assert read("size")["owner"].startswith("client:")


if __name__ == "__main__":
    schemas = output_schemas(REX)
    advertised = output_schemas(SAURUS)
    for executable in (REX, SAURUS):
        missing, extra, checked = inspect(executable, schemas, advertised)
        assert not missing and not extra, (sorted(missing), sorted(extra))
        checked.update(session_mutations(executable, schemas, advertised))
        osc_metadata(executable, schemas)
        print(
            Path(executable).name,
            len(checked),
            "response schemas matched and live samples passed, including OSC metadata.",
        )
