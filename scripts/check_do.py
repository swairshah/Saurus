"""Run identical Lua invocations in disposable homes on both CLI/server pairs."""
import json
from pathlib import Path
import subprocess

from compare import endpoint, REX, SAURUS


CONFIG = '''rex.action{
  name="show",title="Show",
  args={word="string", count="integer?", flag="boolean?", meta="object?", list="array?"},
  run=function(c,a)
    return {origin=c.origin, args=a, globals=rex.args, client=c.client_id~=nil,
      session=c.session_id~=nil, block=c.block_id~=nil}
  end
}
rex.action{name="quiet",title="Quiet",run=function() return true end}
'''


def check(lab, client):
    cli = [client, "-S", lab.address, "--autostart=false", "do"]

    def run(*args, data="", status=0, error="", stderr=None):
        proc = subprocess.run([*cli, *args], input=data, cwd=lab.home, env=lab.env,
                              text=True, capture_output=True, timeout=5)
        assert proc.returncode == status, (client, args, proc.returncode, proc.stderr[:350])
        if error:
            assert proc.stderr.startswith("Error: " + error), (args, proc.stderr)
        else:
            assert proc.stderr == (stderr or ""), (args, proc.stderr)
        return proc.stdout

    def value(*args, **kwargs):
        return json.loads(run(*args, **kwargs))

    read = "return rex.args"
    assert value("-e", read, "first=1", "eq=a=b", "quoted=\"01\"", "leading=01",
                 "flag=false", "n=2e3", "empty=", "items=[2,3]", 'obj={"ok":true}') == {
        "first": 1, "eq": "a=b", "quoted": '"01"', "leading": "01", "flag": False,
        "n": 2000, "empty": "", "items": [2, 3], "obj": {"ok": True},
    }
    assert value("-", "first=hello", data=read) == {"first": "hello"}
    for source, data in (("@args.json", ""), ('{"word":7}', ""), ("-", '{"word":7}')):
        assert value("--eval", read, "--args", source, data=data) == {"word": 7}
    assert run("-e", "return true") == ""
    assert run("-e", "return false") == "false\n"
    assert run("-e", "print(2)", "--json") == "2\nnull\n"
    assert run("-e", "return {n=3}", "--json") == '{\n  "n": 3\n}\n'
    assert run("-e", "rex.stop(4)", "--json", status=4) == ""
    assert run("quiet", "--json") == "null\n"
    assert value("-e", "return {s=rex.session_id,b=rex.block_id,c=rex.client_id}") == {}
    session = value("-s", "study", "-e", "return {s=rex.session_id,b=rex.block_id}")
    assert list(session) == ["s"] and session["s"].startswith("session:")

    pairs = ["word=123", "count=1e3", "flag=YES", "list=[1,2]", 'meta={"hi":4}']
    expected = dict(word="123", count=1000, flag=True, list=[1, 2], meta={"hi": 4})
    assert value("show", "-s", "study", *pairs, "--origin", "key") == {
        "origin": "key", "args": expected, "client": True, "session": True, "block": True,
    }
    assert value("show", "--args", '{"word":1,"extra":true}')["args"] == {"word": 1, "extra": True}
    assert value("init.lua", "-a", "show", "word=123", "--origin", "palette", "-s", "study") == {
        "origin": "palette", "args": {"word": "123"}, "globals": {"word": 123},
        "client": False, "session": True, "block": False,
    }
    assert value("-", "--action", "show", "flag=yes", data=CONFIG)["args"] == {"flag": True}
    assert value("-e", 'return rex.invoke("show",{word="ok"})')["origin"] == "api"
    assert value("-s", "study", "com.superlogical.terminal.size")["columns"] == 80

    for args, error in [
        ([], "requires an ACTION or a SCRIPT"),
        (["-e", read, "x=null", "x=3"], 'argument "x" is given more than once'),
        (["-e", read, "x"], 'argument "x" must be written KEY=VALUE'),
        (["-e", read, "--args", "[]"], "JSON from argument must be an object"),
        (["-e", read, "--args", "{}", "n=3"], "use --args or KEY=VALUE, not both"),
        (["-", "--args", "-"], "read the script or --args from stdin, not both"),
        (["-e", read, "-a", "show"], "--action needs a SCRIPT file"),
        (["show", "flag=on"], "flag: expected true or false"),
        (["show", "list=2"], "list: expected a JSON array"),
        (["show", "count=01"], "count: expected a number"),
        (["show", "extra=5"], 'no argument named "extra"'),
    ]:
        assert run(*args, status=2, error=error) == ""
    run("init.lua", "-a", "missing", status=3, error='init.lua defines no action named "missing"')
    run("-s", "missing", "-e", read, status=3, error='session target "missing" not found')
    run("-e", "error('fail')", status=1, error="-e:1: fail")


def main():
    for server in (SAURUS, REX):
        with endpoint(server) as lab:
            lab("new", "study", "--shell=none", "--", "/bin/cat")
            (lab.home / "init.lua").write_text(CONFIG)
            (lab.home / "args.json").write_text('{"word":7}')
            lab("config", "reload")
            for client in (SAURUS, REX):
                check(lab, client)
                print(f"Lua scripts, arguments, actions and status passed with {Path(client).name} on {Path(server).name}.")


if __name__ == "__main__":
    main()
