"""Probe real response fields on disposable, single-terminal sessions."""

import json
from pathlib import Path
import os
import time
from compare import SAURUS, REX, endpoint
from reverse import bridge


def output_schemas():
    with endpoint(REX) as lab:
        catalog = json.loads(lab("api", "call", "help.all", "{}"))
    methods = catalog["methods"] + [
        m for group in catalog["block_types"] for m in group["methods"]
    ]
    return {m["invoke"]["method"]: m.get("output_schema", {}) for m in methods}


def issues(value, spec, path, extras):
    if not isinstance(spec, dict):
        return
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
    if isinstance(value, list):
        for item in value:
            yield from issues(item, spec.get("items"), path + "[]", extras)
    if isinstance(value, dict):
        properties = spec.get("properties", {})
        for key in spec.get("required", []):
            if key not in value:
                yield path + "." + key + " missing"
        for key, field in value.items():
            if key in properties:
                yield from issues(field, properties[key], path + "." + key, extras)
            elif spec.get("additionalProperties") is False:
                extras.add(path + "." + key)


def inspect(executable, schemas):
    values = {}
    with endpoint(executable) as lab:
        lab("new", "example", "--shell=none", "--", "/bin/cat")
        cmd = [SAURUS, "-S", lab.address, "--autostart=false"]
        with bridge(cmd, lab.env, raw=True) as (send, _):

            def verify(method, **args):
                values[method] = send(method, **args)
                return values[method]

            sid = verify("session.list")["sessions"][0]["session_id"]
            bid = verify("session.attach", session_id=sid)["view"]["windows"][0][
                "focused_block_id"
            ]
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
    failures, extra = set(), set()
    for key, value in values.items():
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
    schemas = output_schemas()
    for executable in (REX, SAURUS):
        missing, extra, n = inspect(executable, schemas)
        assert not missing and not extra, (sorted(missing), sorted(extra))
        osc_metadata(executable, schemas)
        print(
            Path(executable).name,
            n,
            "sample responses passed field and type checks, plus OSC metadata.",
        )
