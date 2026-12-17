"""Run identical Lua invocations in disposable homes on both CLI/server pairs."""
import json
from pathlib import Path
import subprocess
import select

from compare import endpoint, REX, SAURUS
from reverse import bridge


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

    run("-s", "study", "-e", "local pane=rex.block()", status=1,
        error="-e:1: rex.block: there is no current block")
    timer = "running: 1 timer; Ctrl-C to stop\n"
    late = 'rex.after(.001,function() rex.on("session_created",function()end) end)'
    assert run("-e", late, stderr=timer + "Error: -e:1: rex.on: handlers are registered while the script loads\n") == ""
    # rex.wait must not re-enter the script to run timers before it returns.
    waiting = '''rex.after(.01,function()print("tick")end)
local ev,why=rex.wait("window_label_changed",.05)
assert(ev==nil and why=="timeout")
return 42'''
    assert run("-s", "study", "-e", waiting, stderr=timer) == "42\ntick\n"
    # The attach queues a client event before the timer. Both the script
    # globals and the implicit target of session methods must survive it.
    scoped_timer = '''local caller=assert(rex.session_id)
rex.after(.01,function(ctx)
  assert(ctx.session_id==caller and rex.session_id==caller)
  local view=assert(rex.session.view{})
  assert(view.session_id==caller)
  print(view.label)
end)'''
    assert run("-s", "study", "-e", scoped_timer, "--fail-fast", stderr=timer) == "study\n"
    assert run("-e", 'rex.after(.01,function()print("tick")end);rex.sleep(.04);return 3',
               stderr=timer) == "3\ntick\n"
    assert run("-e", 'rex.after(2,function()print("late")end);return 7',
               "--for=50ms", stderr=timer) == "7\n"
    assert run("-e", "rex.after(.01,function() rex.stop(4) end);return 2",
               "--json", status=4, stderr=timer) == "2\n"
    every = 'local n=0; local t; t=rex.every(.01,function() n=n+1;print(n);if n==2 then t:cancel() end end)'
    assert run("-e", every, stderr=timer) == "1\n2\n"
    broken = 'rex.after(.01,function()error("boom")end);rex.after(.04,function()print("later")end)'
    warning = "running: 2 timers; Ctrl-C to stop\nError: -e:1: boom\n"
    assert run("-e", broken, stderr=warning) == "later\n"
    assert run("-e", broken, "--fail-fast", status=1, stderr=warning) == ""
    assert run("-e", "rex.on('session_created',function()end);return 42", "--all",
               "--for", "30ms", stderr="listening: 1 handler, every session; Ctrl-C to stop\n") == "42\n"
    run("show", "--for", "1s", status=2, error="--for needs a SCRIPT")
    run("-e", read, "--for=0", status=2, error="--for must be greater than zero")
    run("-e", read, "--all", "-s", "study", status=2, error="use --all or --session, not both")
    run("init.lua", "-a", "show", "--fail-fast", status=2,
        error="use --fail-fast or --action, not both")

    # Wait for the listener's ready message, then generate real control
    # frames on separate connections. No title polling or startup sleep.
    source = '''rex.on("session_created", function() error("first") end)
rex.on("session_created", function(c,e)
  print(e.source, c.origin, c.session_id==nil, e.payload.session.label)
end)
rex.on("window_created", function(c,e)
  print(e.source, e.label, e.payload.window_id==e.window_id, c.block_id==nil)
  rex.stop(0)
end)
return "ready"'''
    for fail in (False, True):
        flags = ["--fail-fast"] if fail else []
        label = "other_" + Path(client).name + str(int(fail))
        with subprocess.Popen([*cli, "-s", "study", "-e", source, "--for=3s", *flags],
                              cwd=lab.home, env=lab.env, text=True, stdout=subprocess.PIPE,
                              stderr=subprocess.PIPE) as proc:
            try:
                assert select.select([proc.stderr], [], [], 3)[0], "listener did not start"
                line = proc.stderr.readline()
                assert line == "listening: 3 handlers, session study; Ctrl-C to stop\n", line
                lab("new", label, "--shell=none", "--", "/bin/cat")
                if not fail:
                    lab("window", "new", "-s", label, "skip", "--shell=none", "--", "/bin/cat")
                    lab("window", "new", "-s", "study", "wanted", "--shell=none", "--", "/bin/cat")
                out, err = proc.communicate(timeout=5)
            finally:
                if proc.poll() is None:
                    proc.kill()
        assert proc.returncode == int(fail), (proc.returncode, out, err)
        assert err == "Error: -e:1: first\n", err
        expected = f'"ready"\nserver\tevent\ttrue\t{label}\n'
        if not fail:
            expected += "session\twanted\ttrue\ttrue\n"
        assert out == expected, (out, expected)


def check_catalog(lab):
    flags = ["-S", lab.address, "--autostart=false"]

    def actions(client, *args):
        return subprocess.check_output([client, *flags, "actions", *args], cwd=lab.home,
                                       env=lab.env, timeout=5, text=True)

    def compare(*args):
        native = actions(SAURUS, *args)
        reference = actions(REX, *args)
        assert native == reference, (native[:400], reference[:400])
        data = json.loads(actions(SAURUS, *args, "--json"))
        assert data == json.loads(actions(REX, *args, "--json"))
        return data["actions"]

    server_actions = compare()
    assert [a["name"] for a in server_actions[:2]] == ["show", "quiet"]
    assert any(a["name"] == "com.superlogical.terminal.clear" for a in server_actions)
    offered = [{"name": "client.sample", "title": "Sample",
                "args": {"type": "object", "required": ["word"],
                         "properties": {"word": {"type": "string"}, "flag": {"type": "boolean"}}}},
               {"name": "client.none"}]
    with bridge([SAURUS, *flags], lab.env) as (send, wait):
        send("saurus.subscribe", label="Sample", actions=offered)
        wait(lambda msg: msg["type"] == "state")
        app = send("client.list", kinds=["app"])["clients"][0]["client_id"]
        assert compare("-C", "Sample") == offered
        for client in (SAURUS, REX):
            args = [client, *flags, "do", "-C", app, "client.sample", "word=123", "flag=yes"]

            def perform(**reply):
                with subprocess.Popen(args, env=lab.env, cwd=lab.home, text=True,
                                      stdout=subprocess.PIPE, stderr=subprocess.PIPE) as proc:
                    try:
                        request = wait(lambda m: m["type"] == "event" and
                                       m["payload"]["type"] == "client_perform_requested")
                        data = request["payload"]["payload"]
                        assert data["action"] == "client.sample" and data["origin"] == "cli"
                        assert data["args"] == {"word": "123", "flag": True}
                        send("client.reply", call_id=data["call_id"], **reply)
                        out, err = proc.communicate(timeout=4)
                        return proc.returncode, out, err
                    finally:
                        if proc.poll() is None:
                            proc.kill()

            status, out, err = perform(result={"ok": 7})
            assert status == 0 and json.loads(out) == {"ok": 7}, err
            for code, expected in (("invalid_value", 1), ("not_found", 3), ("bad_request", 2),
                                   ("client_unavailable", 4), ("not_supported", 1), ("refused", 1)):
                status, out, err = perform(error={"code": code, "message": "Try another theme."})
                suffix = {"invalid_value": " (invalid_value)",
                          "not_supported": f' Run "{Path(client).name} -C Sample actions" to see what it offers.'}
                assert (status, out, err) == (expected, "", "Error: Try another theme." +
                                               suffix.get(code, "") + "\n"), (client, code, status, out, err)


def main():
    for server in (SAURUS, REX):
        with endpoint(server) as lab:
            lab("new", "study", "--shell=none", "--", "/bin/cat")
            (lab.home / "init.lua").write_text(CONFIG)
            (lab.home / "args.json").write_text('{"word":7}')
            lab("config", "reload")
            check_catalog(lab)
            for client in (SAURUS, REX):
                check(lab, client)
                print(f"Lua arguments, actions, timers, listeners and status passed with {Path(client).name} on {Path(server).name}.")


if __name__ == "__main__":
    main()
