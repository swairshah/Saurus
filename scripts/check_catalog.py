"""Compare explicit endpoints. An unqualified CLI may select an older daemon."""
import json
import subprocess

from compare import SAURUS, REX, endpoint


def structure(schema):
    """Preserve wire constraints and field names even when a field is named title."""
    if isinstance(schema, list):
        return [structure(item) for item in schema]
    if not isinstance(schema, dict):
        return schema
    result = {}
    for key, value in schema.items():
        if key in ("description", "title", "examples", "example", "$comment"):
            continue
        if key in ("properties", "definitions", "$defs"):
            result[key] = {name: structure(item) for name, item in value.items()}
        elif key in ("enum", "required", "type") and isinstance(value, list):
            result[key] = sorted(value)
        else:
            result[key] = structure(value)
    return result


def signature(row):
    schema = row.get("input_schema") or row.get("args_schema") or {}
    props = {}
    for name, desc in schema.get("properties", {}).items():
        kind = desc.get("type", "any")
        props[name] = tuple(sorted(kind)) if isinstance(kind, list) else kind
    return (props, set(schema.get("required", [])), row["invoke"]["method"],
            bool(row.get("local")), structure(schema))


def signatures(catalog):
    result = {row["name"]: signature(row) for row in catalog["methods"]}
    for group in catalog["block_types"]:
        for row in group["methods"]:
            key = group["creator"] + "." + row["name"]
            assert key not in result, key
            result[key] = signature(row)
    return result


def inspect(executable):
    with endpoint(executable) as lab:
        def api(cli, *args):
            return subprocess.check_output(
                [cli, "-S", lab.address, "--autostart=false", "api", *args],
                env=lab.env, cwd=lab.home, timeout=10, text=True,
            )

        # Rex uses HTTP for discovery. Saurus uses help.all over WebSocket.
        catalog = json.loads(api(REX, "list", "--json"))
        expected = signatures(catalog)
        for cli in (REX, SAURUS):
            assert set(api(cli, "list", "-q").splitlines()) == expected.keys()
            assert signatures(json.loads(api(cli, "list", "--json"))) == expected
            for name in ("server.version", "com.superlogical.terminal.format"):
                assert signature(json.loads(api(cli, "describe", name, "--json"))) == expected[name]
        for key in ("llms_html_path", "llms_txt_path"):
            path = catalog["http"][key]
            assert path in ("/llms.html", "/llms.txt")
            guide = subprocess.check_output(
                ["curl", "-q", "--noproxy", "*", "-fsS", "--unix-socket",
                 str(lab.home / "server.sock"), "http://localhost" + path],
                env=lab.env, cwd=lab.home, timeout=10, text=True,
            )
            assert "server.version" in guide and "session.list" in guide and "/api/control" in guide
        return expected


def main():
    original, local = inspect(REX), inspect(SAURUS)
    missing = original.keys() - local.keys()
    common = original.keys() & local.keys()
    changed = sorted(k for k in common if original[k] != local[k])
    print("Reference names", len(original))
    print("Shared names", len(common))
    print("Missing from Saurus", sorted(missing))
    print("Additional Saurus names", sorted(local.keys() - original.keys()))
    print("Matching input schemas including nested fields, invocation and local-only flags", len(common)-len(changed))
    print("Different signatures", changed)
    assert not missing, missing
    assert not changed, changed


if __name__ == "__main__":
    main()
