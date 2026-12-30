"""Exercise speed dial storage, validation, scoping, revision checks, and BLF snapshot reads."""

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest


DIALER = Path(__file__).resolve().parents[1] / "bin/omarchy-dialer"


class SpeedDialCLI(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.home = self.tmp / "home"
        self.runtime = self.tmp / "runtime"
        self.home.mkdir()
        self.runtime.mkdir(mode=0o700)
        self.config_dir = self.home / ".config/omarchy"
        self.config_dir.mkdir(parents=True)
        self.store_path = self.config_dir / "sip_speed_dial.json"
        self.blf_dir = self.runtime / "omarchy-dialer"
        self.blf_path = self.blf_dir / "blf.json"
        self.write_sip_config()

    def write_sip_config(self, username="100", server="pbx.example.invalid", port=5060, transport="udp"):
        cfg = {
            "extension": username,
            "username": username,
            "server": server,
            "port": port,
            "transport": transport,
            "audio_input": "",
            "audio_output": "",
        }
        (self.config_dir / "sip.json").write_text(json.dumps(cfg), encoding="utf-8")

    def run_cli(self, *args, check=False):
        env = dict(os.environ, HOME=str(self.home), XDG_RUNTIME_DIR=str(self.runtime))
        proc = subprocess.run(
            [sys.executable, str(DIALER), "speed-dial", *args],
            env=env,
            capture_output=True,
            text=True,
            check=check,
        )
        return proc.returncode, json.loads(proc.stdout)

    def write_blf_snapshot(
        self,
        *,
        username="100",
        server="pbx.example.invalid",
        port=5060,
        transport="udp",
        domain="tenant-a.example.invalid",
        revision=1,
        heartbeat_mono_ms=None,
        extensions=None,
    ):
        self.blf_dir.mkdir(parents=True, exist_ok=True)
        now_ms = time.monotonic_ns() // 1_000_000
        payload = {
            "version": 1,
            "scope": {
                "username": username,
                "server": server,
                "port": port,
                "transport": transport,
            },
            "domain": domain,
            "revision": revision,
            "heartbeat_mono_ms": now_ms if heartbeat_mono_ms is None else heartbeat_mono_ms,
            "extensions": extensions or {},
        }
        self.blf_path.write_text(json.dumps(payload), encoding="utf-8")
        self.blf_path.chmod(0o600)

    def test_missing_file_is_empty_and_usable_without_blf(self):
        code, data = self.run_cli("list")
        self.assertEqual(code, 0)
        self.assertEqual(data, {
            "revision": 0,
            "domain": "",
            "entries": [],
            "blfAvailable": False,
        })
        self.assertFalse(self.store_path.exists())

    def test_crud_order_permissions_and_revision_guard(self):
        code, res = self.run_cli("save", "--name", "Reception", "--number", "101", "--expected-revision", "0")
        self.assertEqual(code, 0)
        self.assertTrue(res["ok"])
        self.assertEqual(res["revision"], 1)
        self.assertEqual(self.store_path.stat().st_mode & 0o777, 0o600)
        first_id = res["entry"]["id"]

        code, res = self.run_cli("save", "--name", "Support", "--number", "+64 9 555 0100", "--expected-revision", "1")
        self.assertEqual(code, 0)
        self.assertEqual(res["revision"], 2)
        second_id = res["entry"]["id"]
        self.assertEqual([e["name"] for e in res["entries"]], ["Reception", "Support"])

        # Stale revision fails and leaves store unchanged.
        before = self.store_path.read_bytes()
        code, err = self.run_cli("save", "--name", "Stale", "--number", "102", "--expected-revision", "1")
        self.assertEqual(code, 1)
        self.assertFalse(err["ok"])
        self.assertEqual(self.store_path.read_bytes(), before)

        # Update in place preserves order.
        code, res = self.run_cli(
            "save", "--id", first_id, "--name", "Front Desk", "--number", "101", "--expected-revision", "2"
        )
        self.assertEqual(code, 0)
        self.assertEqual(res["revision"], 3)
        self.assertEqual([e["name"] for e in res["entries"]], ["Front Desk", "Support"])

        # Delete removes only target entry.
        code, res = self.run_cli("delete", "--id", second_id, "--expected-revision", "3")
        self.assertEqual(code, 0)
        self.assertEqual(res["revision"], 4)
        self.assertEqual([e["id"] for e in res["entries"]], [first_id])

    def test_move_reorders_entries_with_bounds_and_revision_guard(self):
        _, r1 = self.run_cli("save", "--name", "Alpha", "--number", "101", "--expected-revision", "0", check=True)
        _, r2 = self.run_cli("save", "--name", "Beta", "--number", "102", "--expected-revision", "1", check=True)
        _, r3 = self.run_cli("save", "--name", "Gamma", "--number", "103", "--expected-revision", "2", check=True)
        id_a, id_b, id_c = r1["entry"]["id"], r2["entry"]["id"], r3["entry"]["id"]

        # Boundary moves are no-ops and do not bump revision.
        code, res = self.run_cli("move", "--id", id_a, "--direction", "up", "--expected-revision", "3")
        self.assertEqual(code, 0)
        self.assertTrue(res["ok"])
        self.assertEqual(res["revision"], 3)
        self.assertEqual([e["id"] for e in res["entries"]], [id_a, id_b, id_c])

        code, res = self.run_cli("move", "--id", id_c, "--direction", "down", "--expected-revision", "3")
        self.assertEqual(code, 0)
        self.assertTrue(res["ok"])
        self.assertEqual(res["revision"], 3)
        self.assertEqual([e["id"] for e in res["entries"]], [id_a, id_b, id_c])

        # Move down swaps adjacent entries and bumps revision.
        code, res = self.run_cli("move", "--id", id_a, "--direction", "down", "--expected-revision", "3")
        self.assertEqual(code, 0)
        self.assertTrue(res["ok"])
        self.assertEqual(res["revision"], 4)
        self.assertEqual([e["id"] for e in res["entries"]], [id_b, id_a, id_c])

        # Move up swaps back up and persists across list calls.
        code, res = self.run_cli("move", "--id", id_c, "--direction", "up", "--expected-revision", "4")
        self.assertEqual(code, 0)
        self.assertTrue(res["ok"])
        self.assertEqual(res["revision"], 5)
        self.assertEqual([e["id"] for e in res["entries"]], [id_b, id_c, id_a])
        code, listed = self.run_cli("list")
        self.assertEqual(code, 0)
        self.assertEqual([e["id"] for e in listed["entries"]], [id_b, id_c, id_a])

        # Stale revision and unknown ID fail without mutating the store.
        before = self.store_path.read_bytes()
        code, err = self.run_cli("move", "--id", id_a, "--direction", "up", "--expected-revision", "4")
        self.assertEqual(code, 1)
        self.assertFalse(err["ok"])
        self.assertEqual(self.store_path.read_bytes(), before)

        code, err = self.run_cli("move", "--id", "missing", "--direction", "up", "--expected-revision", "5")
        self.assertEqual(code, 1)
        self.assertFalse(err["ok"])
        self.assertEqual(self.store_path.read_bytes(), before)

    def test_validation_and_watch_constraints(self):
        # Empty/overlong/control chars rejected.
        for name, number in (
            ("   ", "101"),
            ("A" * 65, "101"),
            ("Bad\nName", "101"),
            ("Good", "   "),
            ("Good", "1" * 65),
            ("Good", "101;transport=tcp"),
            ("Good", "101<bad>"),
        ):
            code, err = self.run_cli("save", "--name", name, "--number", number, "--expected-revision", "0")
            self.assertEqual(code, 1, (name, number))
            self.assertFalse(err["ok"])

        # Watch requires confirmed tenant domain.
        code, err = self.run_cli("save", "--name", "Desk", "--number", "101", "--watch", "--expected-revision", "0")
        self.assertEqual(code, 1)
        self.assertIn("domain", err["error"].lower())

        # Invalid domain rejected.
        code, err = self.run_cli("set-domain", "--domain", "bad domain!", "--expected-revision", "0")
        self.assertEqual(code, 1)

        # Confirm domain.
        code, res = self.run_cli("set-domain", "--domain", "Tenant-A.Example.Invalid", "--expected-revision", "0")
        self.assertEqual(code, 0)
        self.assertEqual(res["domain"], "tenant-a.example.invalid")
        self.assertEqual(res["revision"], 1)

        # Watch requires numeric extension.
        code, err = self.run_cli(
            "save", "--name", "Mobile", "--number", "+6495550199", "--watch", "--expected-revision", "1"
        )
        self.assertEqual(code, 1)
        self.assertIn("numeric", err["error"].lower())

        # Numeric extension with confirmed domain succeeds.
        code, res = self.run_cli(
            "save", "--name", "Desk", "--number", "101", "--watch", "--expected-revision", "1"
        )
        self.assertEqual(code, 0)
        self.assertTrue(res["entries"][0]["watch"])
        self.assertEqual(res["entries"][0]["state"], "unknown")

        # Setting the same domain keeps watch enabled.
        code, res = self.run_cli("set-domain", "--domain", "tenant-a.example.invalid", "--expected-revision", "2")
        self.assertEqual(code, 0)
        self.assertTrue(res["entries"][0]["watch"])

        # Changing the domain clears watch opt-ins.
        code, res = self.run_cli("set-domain", "--domain", "tenant-b.example.invalid", "--expected-revision", "2")
        self.assertEqual(code, 0)
        self.assertEqual(res["domain"], "tenant-b.example.invalid")
        self.assertEqual(res["revision"], 3)
        self.assertFalse(res["entries"][0]["watch"])
        self.assertEqual(res["entries"][0]["state"], "")

    def test_account_scoping_isolates_entries(self):
        code, _ = self.run_cli("save", "--name", "Ext A", "--number", "101", "--expected-revision", "0")
        self.assertEqual(code, 0)

        for kwargs in (
            dict(username="200"),
            dict(server="other.example.invalid"),
            dict(port=5061),
            dict(transport="tls"),
        ):
            self.write_sip_config(**kwargs)
            code, data = self.run_cli("list")
            self.assertEqual(code, 0)
            self.assertEqual(data["entries"], [])
            self.assertEqual(data["revision"], 0)

        self.write_sip_config()
        code, data = self.run_cli("list")
        self.assertEqual(code, 0)
        self.assertEqual([e["name"] for e in data["entries"]], ["Ext A"])

    def test_unreadable_file_is_preserved(self):
        corrupt = b"{not valid json"
        self.store_path.write_bytes(corrupt)
        for cmd in (
            ("list",),
            ("save", "--name", "Desk", "--number", "101", "--expected-revision", "0"),
            ("delete", "--id", "abc", "--expected-revision", "0"),
            ("move", "--id", "abc", "--direction", "up", "--expected-revision", "0"),
            ("set-domain", "--domain", "tenant.example.invalid", "--expected-revision", "0"),
        ):
            code, err = self.run_cli(*cmd)
            self.assertEqual(code, 1)
            self.assertFalse(err["ok"])
            self.assertEqual(self.store_path.read_bytes(), corrupt)

    def test_blf_snapshot_fresh_stale_expired_and_mismatched(self):
        self.run_cli("set-domain", "--domain", "tenant-a.example.invalid", "--expected-revision", "0", check=True)
        self.run_cli("save", "--name", "Free Ext", "--number", "101", "--watch", "--expected-revision", "1", check=True)
        self.run_cli("save", "--name", "Ring Ext", "--number", "102", "--watch", "--expected-revision", "2", check=True)
        self.run_cli("save", "--name", "Busy Ext", "--number", "103", "--watch", "--expected-revision", "3", check=True)
        self.run_cli("save", "--name", "Expired Ext", "--number", "104", "--watch", "--expected-revision", "4", check=True)
        self.run_cli("save", "--name", "Unwatched", "--number", "105", "--no-watch", "--expected-revision", "5", check=True)

        now_ms = time.monotonic_ns() // 1_000_000
        self.write_blf_snapshot(
            revision=6,
            heartbeat_mono_ms=now_ms,
            extensions={
                "101": {"state": "free", "lease_deadline_mono_ms": now_ms + 60_000},
                "102": {"state": "ringing", "lease_deadline_mono_ms": now_ms + 60_000},
                "103": {"state": "busy", "lease_deadline_mono_ms": now_ms + 60_000},
                "104": {"state": "busy", "lease_deadline_mono_ms": now_ms - 100},
            },
        )
        code, data = self.run_cli("list")
        self.assertEqual(code, 0)
        self.assertTrue(data["blfAvailable"])
        by_num = {e["number"]: e["state"] for e in data["entries"]}
        self.assertEqual(by_num, {
            "101": "free",
            "102": "ringing",
            "103": "busy",
            "104": "unknown",
            "105": "",
        })

        # Heartbeat older than 5 seconds -> blfAvailable false and all watched unknown.
        self.write_blf_snapshot(
            revision=6,
            heartbeat_mono_ms=now_ms - 5500,
            extensions={"101": {"state": "free", "lease_deadline_mono_ms": now_ms + 60_000}},
        )
        code, data = self.run_cli("list")
        self.assertFalse(data["blfAvailable"])
        self.assertEqual(data["entries"][0]["state"], "unknown")

        # Mismatched scope, domain, or revision -> blfAvailable false.
        for bad in (
            dict(username="999"),
            dict(server="wrong.example.invalid"),
            dict(port=5061),
            dict(transport="tcp"),
            dict(domain="tenant-b.example.invalid"),
            dict(revision=5),
        ):
            self.write_blf_snapshot(
                revision=bad.pop("revision", 6),
                heartbeat_mono_ms=now_ms,
                extensions={"101": {"state": "free", "lease_deadline_mono_ms": now_ms + 60_000}},
                **bad,
            )
            code, data = self.run_cli("list")
            self.assertFalse(data["blfAvailable"], bad)
            self.assertEqual(data["entries"][0]["state"], "unknown")

    def test_leading_dash_values_via_equals_flags(self):
        code, res = self.run_cli(
            "save", "--name=-Front Desk", "--number=-101", "--expected-revision=0"
        )
        self.assertEqual(code, 0)
        self.assertTrue(res["ok"])
        self.assertEqual(res["entry"]["name"], "-Front Desk")
        self.assertEqual(res["entry"]["number"], "-101")

    def test_symlink_and_oversized_blf_snapshots_rejected(self):
        self.run_cli("set-domain", "--domain=tenant-a.example.invalid", "--expected-revision=0", check=True)
        self.run_cli("save", "--name=Desk", "--number=101", "--watch", "--expected-revision=1", check=True)
        now_ms = time.monotonic_ns() // 1_000_000

        # Symlink snapshot must be ignored.
        real_snap = self.tmp / "real_blf.json"
        real_snap.write_text(json.dumps({
            "version": 1,
            "scope": {"username": "100", "server": "pbx.example.invalid", "port": 5060, "transport": "udp"},
            "domain": "tenant-a.example.invalid",
            "revision": 2,
            "heartbeat_mono_ms": now_ms,
            "extensions": {"101": {"state": "free", "lease_deadline_mono_ms": now_ms + 60_000}},
        }), encoding="utf-8")
        self.blf_dir.mkdir(parents=True, exist_ok=True)
        os.symlink(real_snap, self.blf_path)
        code, data = self.run_cli("list")
        self.assertEqual(code, 0)
        self.assertFalse(data["blfAvailable"])
        self.assertEqual(data["entries"][0]["state"], "unknown")
        self.blf_path.unlink()

        # Oversized (> 1 MiB) snapshot must be ignored.
        self.blf_path.write_bytes(b" " * (1024 * 1024 + 64))
        code, data = self.run_cli("list")
        self.assertEqual(code, 0)
        self.assertFalse(data["blfAvailable"])
        self.assertEqual(data["entries"][0]["state"], "unknown")

    def test_invalid_loaded_entry_bounds_rejected_without_overwrite(self):
        bad_store = {
            "version": 1,
            "accounts": {
                "100@pbx.example.invalid:5060;udp": {
                    "scope": {"username": "100", "server": "pbx.example.invalid", "port": 5060, "transport": "udp"},
                    "revision": 1,
                    "domain": "tenant-a.example.invalid",
                    "entries": [
                        {"id": "e1", "name": "Bad\nControl", "number": "101", "watch": False}
                    ],
                }
            },
        }
        raw = json.dumps(bad_store).encode("utf-8")
        self.store_path.write_bytes(raw)
        code, err = self.run_cli("list")
        self.assertEqual(code, 1)
        self.assertFalse(err["ok"])
        self.assertEqual(self.store_path.read_bytes(), raw)


if __name__ == "__main__":
    unittest.main()
