"""Exercise SIP account read/write CLI commands including WSS transport."""

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


DIALER = Path(__file__).resolve().parents[1] / "bin/omarchy-dialer"


class AccountCLI(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.home = self.tmp / "home"
        self.home.mkdir()
        self.commands = self.tmp / "commands"
        self.commands.mkdir()
        systemctl = self.commands / "systemctl"
        systemctl.write_text('#!/bin/sh\ncase "$*" in *is-active*) echo inactive; exit 3;; esac\nexit 0\n')
        systemctl.chmod(0o700)
        self.env = dict(os.environ, HOME=str(self.home), PATH=f"{self.commands}:{os.environ['PATH']}")

    def run_dialer(self, *args, input_text=None):
        return subprocess.run(
            [sys.executable, str(DIALER), *args],
            env=self.env,
            input=input_text,
            text=True,
            capture_output=True,
        )

    def test_set_and_get_account_wss_and_preserve_password_and_codecs(self):
        res = self.run_dialer(
            "set-account",
            "--server", "pbx.example.com",
            "--extension", "101",
            "--username", "101-auth",
            "--port", "7443",
            "--transport", "wss",
            "--stun", "stun:stun.example.com:3478",
            "--password-stdin",
            input_text="s3cr3t-pass\n",
        )
        self.assertEqual(res.returncode, 0, res.stdout + res.stderr)
        saved = json.loads(res.stdout)
        self.assertTrue(saved["ok"])
        self.assertTrue(saved["saved"])
        self.assertFalse(saved["applied"])

        acct_path = self.home / ".baresip/accounts"
        cfg_path = self.home / ".config/omarchy/sip.json"
        self.assertEqual(acct_path.stat().st_mode & 0o777, 0o600)
        self.assertEqual(cfg_path.stat().st_mode & 0o777, 0o600)

        acct_text = acct_path.read_text()
        self.assertIn("<sip:101-auth@pbx.example.com:7443;transport=wss>", acct_text)
        self.assertIn("auth_pass=s3cr3t-pass;", acct_text)
        self.assertIn('medianat=stun;stunserver="stun:stun.example.com:3478"', acct_text)

        cfg = json.loads(cfg_path.read_text())
        self.assertEqual(cfg["transport"], "wss")
        self.assertEqual(cfg["port"], 7443)
        self.assertEqual(cfg["stun_server"], "stun.example.com:3478")
        self.assertNotIn("password", cfg)

        # account command never returns the password
        get_res = self.run_dialer("account")
        self.assertEqual(get_res.returncode, 0, get_res.stderr)
        info = json.loads(get_res.stdout)
        self.assertTrue(info["ok"])
        self.assertTrue(info["has_password"])
        self.assertEqual(info["transport"], "wss")
        self.assertEqual(info["supported_transports"], ["udp", "tcp", "tls", "wss"])
        self.assertNotIn("s3cr3t-pass", get_res.stdout)

        # Reorder codecs manually, then update transport with empty password stdin
        acct_path.write_text(
            acct_text.replace(
                "audio_codecs=G722/16000/1,PCMA/8000/1,PCMU/8000/1",
                "audio_codecs=PCMU/8000/1,PCMA/8000/1,G722/16000/1",
            )
        )
        res2 = self.run_dialer(
            "set-account",
            "--server", "pbx.example.com",
            "--extension", "101",
            "--username", "101-auth",
            "--port", "5061",
            "--transport", "tls",
            "--stun", "",
            "--password-stdin",
            input_text="\n",
        )
        self.assertEqual(res2.returncode, 0, res2.stdout + res2.stderr)
        acct_text2 = acct_path.read_text()
        self.assertIn("<sip:101-auth@pbx.example.com:5061;transport=tls>", acct_text2)
        self.assertIn("auth_pass=s3cr3t-pass;", acct_text2)
        self.assertIn("audio_codecs=PCMU/8000/1,PCMA/8000/1,G722/16000/1", acct_text2)
        self.assertNotIn("medianat=stun", acct_text2)

    def test_validation_errors(self):
        # Missing password on new account
        res = self.run_dialer(
            "set-account", "--server", "pbx.example.com", "--extension", "10",
            "--transport", "udp", "--password-stdin", input_text="\n",
        )
        self.assertEqual(res.returncode, 1)
        self.assertIn("password is required", json.loads(res.stdout)["error"].lower())

        # Invalid character in server
        res = self.run_dialer(
            "set-account", "--server", "bad;host", "--extension", "10",
            "--transport", "udp", "--password-stdin", input_text="pw\n",
        )
        self.assertEqual(res.returncode, 1)

        # Invalid port
        res = self.run_dialer(
            "set-account", "--server", "pbx.example.com", "--extension", "10",
            "--port", "99999", "--transport", "udp", "--password-stdin", input_text="pw\n",
        )
        self.assertEqual(res.returncode, 1)


if __name__ == "__main__":
    unittest.main()
