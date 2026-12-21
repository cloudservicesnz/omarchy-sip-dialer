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
        fake.write_text('#!/bin/sh\ncase "$*" in *is-active*) exit 1;; esac\n')
        fake.chmod(0o700)
    fake = commands / "sleep"
    fake.write_text("#!/bin/sh\nexit 0\n")
    fake.chmod(0o700)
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
    config = profile / ".baresip/config"
    original = config.read_text() + "\n# Existing user setting\n"
    config.write_text(original)
    install("--upgrade")
    assert account.read_text() == account_contents
    assert json.loads(prefs.read_text()) == dict(mode="speaker", volume=40)
    assert config.read_text() == original
    assert (profile / ".local/share/omarchy-dialer/desk-chirp.wav").is_file()
print("Clean install and upgrade fixtures passed")
