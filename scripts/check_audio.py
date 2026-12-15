"""Use only generated PCM and private software endpoints. No system audio."""
import json
from pathlib import Path
import subprocess
import time
import wave

from compare import SAURUS, REX, endpoint
from reverse import bridge


def test_status(binary):
    with endpoint(binary) as lab:
        lab("new", "sound", "--shell=none", "--", "/bin/cat")
        sid = json.loads(lab("ls", "--json"))["sessions"][0]["session_id"]
        cmd = [SAURUS, "-S", lab.address, "--autostart=false"]
        with bridge(cmd, lab.env, raw=True) as (api, _):
            api("session.attach", session_id=sid)
            for kind in ("microphone","speaker"):
                res = api("session.new_block", session_id=sid, flavor="com.superlogical.audio."+kind)
                bid = res["block_id"]
                pair = dict(session_id=sid, block_id=bid)
                initial = api("com.superlogical.audio.status", **pair)
                assert initial["flavor"] == kind and not initial["source"]["streaming"]
                if binary == SAURUS and not Path("/Library/Audio/Plug-Ins/HAL/SaurusAudio.driver").exists():
                    assert initial["backend"] == "coreaudio_driver" and initial["ready"] is False, initial
                    assert initial["problems"][0]["code"] == "driver_not_installed", initial
                assert api("block.method", method="status", **pair) == initial
                view = api("session.describe_block", **pair)
                assert view["block"]["placement"] == "detached" and "status_changed" in view["api"]["events"]
                assert "backend" in lab(kind, "status", "-s", sid)
                local = subprocess.check_output([*cmd, kind,"status","-s",sid], env=lab.env, cwd=lab.home, text=True)
                assert initial["backend"] in local and initial["source"]["client_id"] in local
                api("session.disown_block", session_id=sid, block_ids=[bid])
                assert "source" not in api("block.method",method="status",**pair)
                api("block.close", **pair)
        print(f"Verified audio status, ownership and release on {Path(binary).name}.")


def streams(client):
    with endpoint(SAURUS) as lab:
        lab("new", "sound", "--shell=none", "--", "/bin/cat")
        args = ["-S", lab.address, "--autostart=false", "-s", "sound"]
        def run(binary, *tail, raw=None):
            p = subprocess.run([binary,*args,*tail], cwd=lab.home, env=lab.env, input=raw,
                               capture_output=True, timeout=6)
            assert not p.returncode, (p.returncode,p.stdout[:160],p.stderr[:250])
            return p.stdout
        def status(kind):
            return json.loads(run(SAURUS, kind, "status", "--json"))
        for kind, action, rate, channels in (("microphone","listen",16000,1), ("speaker","play",48000,2)):
            fixture = lab.home / ("pcm-"+kind+".wav")
            samples = bytes(range(160)) * (rate * 2 * channels // 1600)
            with wave.open(str(fixture),"wb") as src:
                src.setparams((channels,2,rate,0,"NONE",""))
                src.writeframes(samples)
            destination = lab.home / ("output-"+kind+".wav")
            arg = "-" if channels == 1 else str(fixture)
            with subprocess.Popen([SAURUS,*args,kind,action,arg],cwd=lab.home,env=lab.env,
                                  stdout=subprocess.PIPE,stderr=subprocess.PIPE) as device:
                try:
                    for _ in range(80):
                        if device.poll() is not None:
                            raise ValueError(device.stderr.read()[:340])
                        if status(kind).get("backend") == "pipe_source":
                            break
                        time.sleep(.025)
                    else:
                        raise AssertionError("software device did not start")
                    if channels == 1:
                        if client == REX:
                            run(client,kind,"send","--wait","-",raw=samples)
                        else:
                            run(client,kind,"send","--wait",str(fixture))
                    else:
                        run(client,kind,"record","--duration","1s",str(destination))
                    received, err = device.communicate(timeout=5)
                    assert device.returncode == 0, err[:220]
                    if channels == 2:
                        with wave.open(str(destination),"rb") as dst:
                            assert (dst.getframerate(), dst.getnchannels(), dst.getsampwidth()) == (rate,channels,2)
                            received = dst.readframes(dst.getnframes())
                    assert received == samples, (kind,len(received),len(samples))
                    now = status(kind)
                    assert now["backend"] != "pipe_source" and "source" not in now, now
                    print(f"{Path(client).name} {kind} matched all {len(samples)} bytes.")
                finally:
                    if device.poll() is None:
                        device.terminate()


if __name__ == "__main__":
    for executable in [SAURUS, REX]:
        test_status(executable)
        streams(executable)
