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
    assert "omarchy_blf.so" not in config.read_text()

    # Save speed dial entries and verify they survive upgrades.
    sd_saved = json.loads(run_dialer(
        "speed-dial", "save", "--name", "Reception", "--number", "101", "--expected-revision", "0"
    ))
    assert sd_saved["ok"] and sd_saved["revision"] == 1
    sd_path = profile / ".config/omarchy/sip_speed_dial.json"
    assert sd_path.stat().st_mode & 0o777 == 0o600

    original = config.read_text() + "\n# Existing user setting\n"
    config.write_text(original)
    # Upgrade with BLF module absent: config untouched and speed dial preserved.
    env_no_blf = dict(env, BARESIP_MODULE_DIR=str(profile / "no-blf-modules"))
    subprocess.run(["bash", str(project / "install.sh"), "--upgrade"],
                   env=env_no_blf, check=True, capture_output=True)
    assert account.read_text() == reordered_account
    assert json.loads(run_dialer("codecs"))["codecs"] == new_codec_order
    assert json.loads(prefs.read_text()) == dict(mode="speaker", volume=49, tone="soft-bell")
    assert config.read_text() == original
    assert "omarchy_blf.so" not in config.read_text()
    assert json.loads(run_dialer("speed-dial", "list"))["entries"][0]["name"] == "Reception"
    assert (sounds / "desk-chirp.wav").is_file()
    assert (sounds / "soft-bell.wav").is_file()
    assert run_dialer("test-ringer", "default", "49") == str(sounds / "soft-bell.wav")

    # Upgrade with BLF module present: adds exactly one module_app stanza, idempotent on repeat.
    blf_mod_dir = profile / "blf-modules"
    blf_mod_dir.mkdir()
    (blf_mod_dir / "omarchy_blf.so").write_bytes(b"fixture-module")
    env_with_blf = dict(env, BARESIP_MODULE_DIR=str(blf_mod_dir))
    subprocess.run(["bash", str(project / "install.sh"), "--upgrade"],
                   env=env_with_blf, check=True, capture_output=True)
    cfg_after = config.read_text()
    assert cfg_after.count("module_app omarchy_blf.so") == 1
    subprocess.run(["bash", str(project / "install.sh"), "--upgrade"],
                   env=env_with_blf, check=True, capture_output=True)
    assert config.read_text().count("module_app omarchy_blf.so") == 1
    assert json.loads(run_dialer("speed-dial", "list"))["entries"][0]["name"] == "Reception"

    # Uninstall with keep-settings preserves sip_speed_dial.json.
    subprocess.run(["bash", str(project / "uninstall.sh")],
                   env=env_with_blf, input="n\n", text=True, check=True, capture_output=True)
    assert sd_path.is_file()

    # Fresh install with BLF module present includes module_app omarchy_blf.so once.
    fresh = profile / "fresh-home"
    fresh.mkdir()
    env_fresh = dict(env_with_blf, HOME=str(fresh))
    subprocess.run(
        ["bash", str(project / "install.sh"), "--non-interactive",
         "--server", "pbx.example.invalid", "--password", "fixture-password"],
        env=env_fresh, check=True, capture_output=True,
    )
    assert (fresh / ".baresip/config").read_text().count("module_app omarchy_blf.so") == 1

    # Uninstall with remove-settings deletes sip_speed_dial.json.
    subprocess.run(["bash", str(project / "uninstall.sh")],
                   env=env_with_blf, input="y\n", text=True, check=True, capture_output=True)
    assert not sd_path.exists()
print("Clean install and upgrade fixtures passed")
