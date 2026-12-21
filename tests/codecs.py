"""Exercise account codec settings without restarting a real user service."""

import json
from pathlib import Path
import runpy
import subprocess
import tempfile
import unittest
from unittest.mock import Mock, patch


DIALER = Path(__file__).resolve().parents[1] / "bin/omarchy-dialer"
ORDER = ["G722/16000/1", "PCMA/8000/1", "opus/48000/2"]
ORIGINAL = ",".join(ORDER)
ACCOUNT = (
    '"Desk <phone>" <sip:desk@pbx.example:5060;transport=tls>;'
    'auth_pass="secret;audio_codecs=incorrect";'
    f'audio_codecs={ORIGINAL};regint=60\r\n'
)
ACCOUNTS = (
    "# A comment\r\n"
    "<sip:another@pbx.example:5060>;audio_codecs=PCMU\r\n"
    + ACCOUNT
)


class CodecSettings(unittest.TestCase):
    def setUp(self):
        profile = self.enterContext(tempfile.TemporaryDirectory())
        self.path = Path(profile) / "accounts"
        self.path.write_bytes(ACCOUNTS.encode())
        dialer = runpy.run_path(str(DIALER))
        self.read = dialer["cmd_codecs"]
        self.set_order = dialer["set_codec_order"]
        self.check_apply = dialer["check_codec_apply"]
        self.globals = self.set_order.__globals__
        self.running = Mock(return_value=False)
        self.enterContext(patch.dict(self.globals, {
            "ACCOUNTS_PATH": self.path,
            "load_sip_config": lambda: {"username": "desk", "server": "PBX.example"},
            "check_codec_apply": self.running,
        }))

    def test_only_target_codec_order_changes(self):
        new_order = ORDER[::-1]
        self.assertEqual(self.set_order(new_order, ORIGINAL)[:3], (True, True, False))
        self.assertEqual(
            self.path.read_bytes(),
            ACCOUNTS.replace(ORIGINAL, ",".join(new_order)).encode(),
        )
        self.assertEqual(self.path.stat().st_mode & 0o777, 0o600)

    def test_stale_and_invalid_edits_leave_the_file_untouched(self):
        with self.assertRaisesRegex(ValueError, "changed"):
            self.set_order(ORDER[::-1], ",".join(ORDER[::-1]))
        with self.assertRaisesRegex(ValueError, "Reorder"):
            self.set_order(["PCMA/8000/1", "PCMA/8000/1", "G722/16000/1"], ORIGINAL)
        self.assertEqual(self.path.read_bytes(), ACCOUNTS.encode())
        self.running.assert_not_called()

    def test_codec_defaults_and_ambiguous_accounts(self):
        for accounts, message in (
            (ACCOUNTS.replace(f";audio_codecs={ORIGINAL}", ""), "Baresip defaults"),
            (ACCOUNTS + ACCOUNT, "unique Baresip account"),
            (ACCOUNTS.replace(ORIGINAL, "PCMU PCMA"), "format is unsupported"),
            (ACCOUNTS.replace('incorrect"', "incorrect"), "unmatched quote"),
        ):
            with self.subTest(message=message):
                self.path.write_bytes(accounts.encode())
                with patch("builtins.print") as output:
                    self.assertEqual(self.read(), 0)
                result = json.loads(output.call_args.args[0])
                self.assertFalse(result["editable"])
                self.assertIn(message, result["message"])

    def test_busy_call_rejects_an_edit(self):
        self.running.side_effect = ValueError("Wait for all calls to end")
        with self.assertRaisesRegex(ValueError, "Wait"):
            self.set_order(ORDER[::-1], ORIGINAL)
        self.assertEqual(self.path.read_bytes(), ACCOUNTS.encode())

    def test_idle_check_reads_all_accounts_and_requires_consistent_calls(self):
        client = Mock()
        with patch.dict(self.globals, {"BaresipClient": Mock(return_value=client)}):
            with patch("subprocess.run", return_value=Mock(stdout="active")):
                client.send_command.return_value = {
                    "ok": True,
                    "data": "Active calls (0)\nActive calls (1)\n [line 1, id fixture]",
                }
                with self.assertRaisesRegex(ValueError, "Wait for all calls"):
                    self.check_apply()
                client.send_command.return_value["data"] = "Active calls (0)\n [line 1, id fixture]"
                with self.assertRaisesRegex(ValueError, "verify"):
                    self.check_apply()
                client.send_command.return_value["data"] = "Active calls (0)\nActive calls (0)"
                self.assertTrue(self.check_apply())

    def test_call_arriving_before_restart_leaves_order_saved(self):
        self.running.side_effect = [True, ValueError("Wait for all calls to end")]
        self.assertEqual(self.set_order(ORDER[::-1], ORIGINAL)[:3], (False, True, False))
        self.assertIn(",".join(ORDER[::-1]).encode(), self.path.read_bytes())

    def test_restart_failure_and_same_order_retry(self):
        self.running.return_value = True
        restart_failure = subprocess.CalledProcessError(1, "systemctl")
        with patch("subprocess.run", side_effect=restart_failure):
            self.assertEqual(self.set_order(ORDER[::-1], ORIGINAL)[:3], (False, True, False))
        inode = self.path.stat().st_ino
        client = Mock()
        client.send_command.return_value = {"ok": True, "data": "Active calls (0)"}
        with patch.dict(self.globals, {"BaresipClient": Mock(return_value=client)}):
            with patch("subprocess.run") as run:
                saved_order = ",".join(ORDER[::-1])
                self.assertEqual(self.set_order(ORDER[::-1], saved_order)[:3], (True, True, True))
        self.assertEqual(run.call_args.args[0], ["systemctl", "--user", "restart", "baresip.service"])
        self.assertEqual(self.path.stat().st_ino, inode)


if __name__ == "__main__":
    unittest.main()
