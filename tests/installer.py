"""Exercise installation and upgrade in a temporary profile."""
import json
import os
from pathlib import Path
import subprocess
import tempfile

project = Path(__file__).resolve().parents[1]
with tempfile.TemporaryDirectory() as tmp:
    profile = Path(tmp)
    commands = profile / "commands"
    commands.mkdir()
    for name in ("pacman", "systemctl", "omarchy-shell", "journalctl"):
        fake = commands / name
        fake.write_text('#!/bin/sh\ncase "$*" in *is-active*) echo inactive; exit 3;; esac\n')
        fake.chmod(0o700)
    fake = commands / "sleep"
    fake.write_text("#!/bin/sh\nexit 0\n")
    fake.chmod(0o700)
    pactl = commands / "pactl"
    pactl.write_text("#!/bin/sh\nexit 0\n")
    pactl.chmod(0o700)
    paplay = commands / "paplay"
    paplay.write_text('#!/bin/sh\nfor tone do :; done\nprintf "%s\\n" "$tone"\n')
    paplay.chmod(0o700)
    env = dict(os.environ, HOME=tmp, PATH=f"{commands}:{os.environ['PATH']}")
    def install(*args):
        subprocess.run(["bash", str(project / "install.sh"), *args],
                       env=env, check=True, capture_output=True)
    install("--non-interactive", "--server", "pbx.example.invalid",
            "--password", "fixture-password")
    account = profile / ".baresip/accounts"
    account_contents = account.read_text()
    assert account.stat().st_mode & 0o777 == 0o600
    assert "auth_pass=fixture-password;" in account_contents
    assert "audio_codecs=G722/16000/1,PCMA/8000/1,PCMU/8000/1" in account_contents
    assert ";medianat=" not in account_contents
    prefs = profile / ".config/omarchy/sip_ringer.json"
    prefs.write_text(json.dumps(dict(mode="speaker", volume=40)))
    dialer = profile / ".local/bin/omarchy-dialer"
    sounds = profile / ".local/share/omarchy-dialer"

    def run_dialer(*args):
        return subprocess.run([str(dialer), *args], env=env, check=True,
                              capture_output=True, text=True).stdout.strip()

    codec_order = ["G722/16000/1", "PCMA/8000/1", "PCMU/8000/1"]
    assert json.loads(run_dialer("codecs"))["codecs"] == codec_order
    new_codec_order = list(reversed(codec_order))
    result = json.loads(run_dialer("set-codecs", "--expected", ",".join(codec_order), *new_codec_order))
    assert result["saved"] and not result["applied"]
    needle = "audio_codecs=" + ",".join(codec_order)
    before, _, after = account_contents.rpartition(needle)
    reordered_account = before + "audio_codecs=" + ",".join(new_codec_order) + after
    assert account.read_text() == reordered_account

    devices = json.loads(run_dialer("devices"))
    assert devices["ringer"] == dict(mode="speaker", volume=40, tone="desk-chirp")
    assert {"desk-chirp", "soft-bell"} <= {tone["value"] for tone in devices["ring_tones"]}
    assert run_dialer("test-ringer", "default", "40") == str(sounds / "desk-chirp.wav")
    run_dialer("set-ringer", "speaker", "40", "--tone", "soft-bell")
    run_dialer("set-ringer", "speaker", "49")
    assert run_dialer("test-ringer", "default", "49") == str(sounds / "soft-bell.wav")
    (sounds / "soft-bell.wav").unlink()
    assert run_dialer("test-ringer", "default", "49") == str(sounds / "desk-chirp.wav")
    assert json.loads(run_dialer("devices"))["ringer"] == dict(mode="speaker", volume=49, tone="desk-chirp")
    config = profile / ".baresip/config"
    original = config.read_text() + "\n# Existing user setting\n"
    config.write_text(original)
    install("--upgrade")
    assert account.read_text() == reordered_account
    assert json.loads(run_dialer("codecs"))["codecs"] == new_codec_order
    assert json.loads(prefs.read_text()) == dict(mode="speaker", volume=49, tone="soft-bell")
    assert config.read_text() == original
    assert (sounds / "desk-chirp.wav").is_file()
    assert (sounds / "soft-bell.wav").is_file()
    assert run_dialer("test-ringer", "default", "49") == str(sounds / "soft-bell.wav")
print("Clean install and upgrade fixtures passed")
