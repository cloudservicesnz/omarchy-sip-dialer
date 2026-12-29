#!/usr/bin/env python3
import argparse
import io
import json
import os
import pathlib
import runpy
import tempfile
from contextlib import redirect_stdout

BASE = pathlib.Path(__file__).resolve().parents[1]
MOD = runpy.run_path(str(BASE / "bin/omarchy-dialer"))


class FakeClient:
    def __init__(self, listcalls_data="", responses=None):
        self.listcalls_data = listcalls_data
        self.responses = responses or {}
        self.commands = []

    def send_command(self, cmd, params=None):
        self.commands.append((cmd, params))
        if cmd == "listcalls":
            return {"ok": True, "data": self.listcalls_data}
        if cmd in self.responses:
            val = self.responses[cmd]
            return val(params) if callable(val) else val
        return {"ok": True, "data": ""}


def run_capture(fn, *args):
    buf = io.StringIO()
    with redirect_stdout(buf):
        code = fn(*args)
    return code, buf.getvalue()


def test_parse_active_calls():
    fn = MOD["parse_active_calls"]
    sample = (
        "\nUser-Agent: test0@pbx.local\n"
        "--- Active calls (2) ---\n"
        "  [line 1, id aaa111]  0:01:05  ESTABLISHED  (on hold)  sip:101@pbx.local\n"
        "> [line 2, id bbb222]  0:00:12  ESTABLISHED             sip:102@pbx.local\n"
    )
    parsed = fn(sample, ok=True)
    assert parsed["calls_verified"] is True
    assert parsed["calls_count"] == 2
    assert len(parsed["calls"]) == 2
    assert parsed["calls"][0]["hold"] is True
    assert parsed["calls"][0]["selected"] is False
    assert parsed["calls"][0]["peer_short"] == "101"
    assert parsed["calls"][1]["hold"] is False
    assert parsed["calls"][1]["selected"] is True
    assert parsed["calls"][1]["id"] == "bbb222"
    assert parsed["connected"] is True
    assert parsed["ringing"] is False

    empty = fn("--- Active calls (0) ---\n", ok=True)
    assert empty["calls_verified"] is True
    assert empty["calls_count"] == 0
    assert empty["calls"] == []
    assert empty["active_call"] is None


def test_pbx_codes_validation():
    defaults = MOD["load_pbx_codes"]({})
    assert defaults["dnd_on"] == "*78"
    assert defaults["record"] == "*2"
    assert defaults["voicemail"] == "*97"

    custom = MOD["load_pbx_codes"]({"pbx_codes": {"record": "", "park": "700"}})
    assert custom["record"] == ""
    assert custom["park"] == "700"
    assert custom["dnd_on"] == "*78"

    validate = MOD["validate_pbx_code"]
    assert validate("  *98 ") == "*98"
    assert validate("") == ""
    for bad in ("*78;evil", "a b", "x" * 40, "*1\n2"):
        try:
            validate(bad)
        except ValueError:
            pass
        else:
            raise AssertionError(f"Expected ValueError for {bad!r}")


def test_commands():
    with tempfile.TemporaryDirectory() as d:
        cfg_path = os.path.join(d, "sip.json")
        state_path = os.path.join(d, "call_state.json")
        with open(cfg_path, "w", encoding="utf-8") as f:
            json.dump({"server": "pbx.local", "extension": "100", "username": "100"}, f)

        g = MOD["cmd_dnd"].__globals__
        orig = {k: g[k] for k in ("CONFIG_PATH", "CALL_STATE_FILE", "BaresipClient", "is_service_running")}
        try:
            g["CONFIG_PATH"] = cfg_path
            g["CALL_STATE_FILE"] = state_path
            g["is_service_running"] = lambda: True

            # DND on while idle sends dnd yes and dials *78
            idle_cli = FakeClient("--- Active calls (0) ---\n")
            g["BaresipClient"] = lambda: idle_cli
            rc, out = run_capture(MOD["cmd_dnd"], argparse.Namespace(mode="on"))
            assert rc == 0 and json.loads(out)["dnd"] is True
            assert ("dnd", "yes") in idle_cli.commands
            assert ("dial", "sip:*78@pbx.local") in idle_cli.commands

            # DND off while in call sends dnd no without interrupting call
            busy_cli = FakeClient(
                "--- Active calls (1) ---\n> [line 1, id c1]  0:00:05  ESTABLISHED  sip:101@pbx.local\n"
            )
            g["BaresipClient"] = lambda: busy_cli
            rc, out = run_capture(MOD["cmd_dnd"], argparse.Namespace(mode="off"))
            assert rc == 0 and json.loads(out)["dnd"] is False
            assert ("dnd", "no") in busy_cli.commands
            assert not any(cmd == "dial" for cmd, _ in busy_cli.commands)

            # Mute toggle
            mute_cli = FakeClient(responses={"mute": {"ok": True, "data": "\ncall muted\n"}})
            g["BaresipClient"] = lambda: mute_cli
            rc, out = run_capture(MOD["cmd_mute"], argparse.Namespace(mode="toggle"))
            assert rc == 0 and json.loads(out)["muted"] is True

            # Hold toggle (live -> hold)
            hold_cli = FakeClient(
                "--- Active calls (1) ---\n> [line 1, id c1]  0:00:05  ESTABLISHED  sip:101@pbx.local\n"
            )
            g["BaresipClient"] = lambda: hold_cli
            rc, out = run_capture(MOD["cmd_hold"], argparse.Namespace(mode="toggle", target=None))
            assert rc == 0 and json.loads(out)["hold"] is True
            assert ("hold", None) in hold_cli.commands

            # Transfer & attended transfer & conference
            xfer_cli = FakeClient()
            g["BaresipClient"] = lambda: xfer_cli
            rc, out = run_capture(MOD["cmd_transfer"], argparse.Namespace(number="200"))
            assert rc == 0 and ("transfer", "sip:200@pbx.local") in xfer_cli.commands

            rc, out = run_capture(MOD["cmd_att_transfer"], argparse.Namespace(number="201"))
            assert rc == 0 and ("atransferstart", "sip:201@pbx.local") in xfer_cli.commands
            rc, _ = run_capture(MOD["cmd_complete_transfer"], argparse.Namespace())
            assert rc == 0 and ("atransferexec", None) in xfer_cli.commands

            rc, _ = run_capture(MOD["cmd_conference"], argparse.Namespace())
            assert rc == 0 and ("conference", None) in xfer_cli.commands

            # Record DTMF toggle (*2)
            rc, out = run_capture(MOD["cmd_record"], argparse.Namespace())
            assert rc == 0 and json.loads(out)["recording"] is True
            assert ("sndcode", "*") in xfer_cli.commands and ("sndcode", "2") in xfer_cli.commands

            # Park (*5900), pickup (**101), voicemail (*97)
            rc, out = run_capture(MOD["cmd_park"], argparse.Namespace())
            assert rc == 0 and ("transfer", "sip:*5900@pbx.local") in xfer_cli.commands
            rc, _ = run_capture(MOD["cmd_pickup"], argparse.Namespace(extension="101"))
            assert rc == 0 and ("dial", "sip:**101@pbx.local") in xfer_cli.commands
            rc, _ = run_capture(MOD["cmd_voicemail"], argparse.Namespace())
            assert rc == 0 and ("dial", "sip:*97@pbx.local") in xfer_cli.commands

            # Update PBX codes
            rc, out = run_capture(
                MOD["cmd_set_pbx_codes"],
                argparse.Namespace(
                    dnd_on="", dnd_off="", record="*9", park="*5901", pickup="*8", voicemail="*98"
                ),
            )
            assert rc == 0
            saved = json.loads(out)["codes"]
            assert saved["dnd_on"] == "" and saved["record"] == "*9" and saved["voicemail"] == "*98"
        finally:
            g.update(orig)


if __name__ == "__main__":
    test_parse_active_calls()
    test_pbx_codes_validation()
    test_commands()
    print("Passed: pbx unit tests")
