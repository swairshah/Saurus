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
    return failures, extra, len(values)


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
        missing, extra, n = inspect(executable, schemas, advertised)
        assert not missing and not extra, (sorted(missing), sorted(extra))
        osc_metadata(executable, schemas)
        print(
            Path(executable).name,
            n,
            "response schemas matched and live samples passed, including OSC metadata.",
        )
