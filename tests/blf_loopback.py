"""Isolated loopback verification for omarchy_blf.so over UDP, TCP, and TLS.

Covers registration, Digest auth challenges (401), 423 Min-Expires negotiation,
early NOTIFY, dialog-info state transitions, tenant mismatch rejection, refresh,
reconnect after termination, and expiry-zero unsubscribe.
"""

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import secrets
import shutil
import socket
import ssl
import subprocess
import sys
import tempfile
import threading
import time


PROJECT = Path(__file__).resolve().parents[1]
DIALER = PROJECT / "bin/omarchy-dialer"
REALM = "loopback.example.invalid"
USER = "100"
PASSWORD = "fixture-loopback-password"
TENANT = "tenant-a.example.invalid"
WRONG_TENANT = "tenant-b.example.invalid"


def md5_hex(text: str) -> str:
    return hashlib.md5(text.encode("utf-8")).hexdigest()


def parse_sip_message(raw: bytes):
    head, _, body = raw.partition(b"\r\n\r\n")
    lines = head.decode("utf-8", errors="replace").split("\r\n")
    if not lines or not lines[0]:
        return None
    start_parts = lines[0].split(" ", 2)
    headers = {}
    for line in lines[1:]:
        if ":" in line:
            k, v = line.split(":", 1)
            headers.setdefault(k.strip().lower(), []).append(v.strip())
    return {
        "start_line": lines[0],
        "parts": start_parts,
        "headers": headers,
        "body": body.decode("utf-8", errors="replace"),
    }


def first_hdr(msg, name, default=""):
    vals = msg["headers"].get(name.lower())
    return vals[0] if vals else default


def verify_digest_auth(msg, method: str, nonce: str) -> bool:
    auth = first_hdr(msg, "authorization")
    if not auth.lower().startswith("digest "):
        return False
    params = {}
    for m in re.finditer(r'([a-zA-Z0-9_-]+)=(?:"([^"]*)"|([^,\s]+))', auth[7:]):
        params[m.group(1).lower()] = m.group(2) if m.group(2) is not None else m.group(3)
    if params.get("username") != USER or params.get("realm") != REALM or params.get("nonce") != nonce:
        return False
    uri = params.get("uri", "")
    ha1 = md5_hex(f"{USER}:{REALM}:{PASSWORD}")
    ha2 = md5_hex(f"{method}:{uri}")
    expected = md5_hex(f"{ha1}:{nonce}:{ha2}")
    return params.get("response") == expected


def dialog_xml(ext: str, tenant: str, version: int, state: str, dialogs=()):
    parts = [
        '<?xml version="1.0"?>',
        f'<dialog-info xmlns="urn:ietf:params:xml:ns:dialog-info" '
        f'version="{version}" state="{state}" entity="sip:{ext}@{tenant}">',
    ]
    for dlg_id, dlg_state in dialogs:
        parts.append(f'  <dialog id="{dlg_id}"><state>{dlg_state}</state></dialog>')
    parts.append("</dialog-info>")
    return "\r\n".join(parts)


class LoopbackSipServer:
    def __init__(self, transport: str, certfile=None, keyfile=None):
        self.transport = transport
        self.certfile = certfile
        self.keyfile = keyfile
        self.nonce = secrets.token_hex(8)
        self.stop_event = threading.Event()
        self.lock = threading.Lock()
        self.events = {
            "register_challenged": False,
            "registered": False,
            "subscribe_challenged": False,
            "subscribe_423_sent": False,
            "subscribe_ok_count": 0,
            "refresh_count": 0,
            "unsubscribe_seen": False,
            "notify_200_count": 0,
        }
        self.active_sub = None
        self.peer_conn = None
        self.peer_addr = None
        self.sock = None
        self.port = 0
        self.thread = None

    def start(self):
        if self.transport == "udp":
            self.sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
            self.sock.bind(("127.0.0.1", 0))
            self.sock.settimeout(0.2)
            self.port = self.sock.getsockname()[1]
            self.thread = threading.Thread(target=self._udp_loop, daemon=True)
        else:
            self.sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
            self.sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            self.sock.bind(("127.0.0.1", 0))
            self.sock.listen(8)
            self.sock.settimeout(0.2)
            self.port = self.sock.getsockname()[1]
            self.thread = threading.Thread(target=self._tcp_accept_loop, daemon=True)
        self.thread.start()

    def stop(self):
        self.stop_event.set()
        if self.peer_conn:
            try:
                self.peer_conn.close()
            except OSError:
                pass
        if self.sock:
            try:
                self.sock.close()
            except OSError:
                pass
        if self.thread:
            self.thread.join(timeout=2)

    def _send(self, payload: bytes, conn=None, addr=None):
        if self.transport == "udp":
            target = addr or self.peer_addr
            if target:
                self.sock.sendto(payload, target)
        else:
            target_conn = conn or self.peer_conn
            if target_conn:
                target_conn.sendall(payload)

    def _udp_loop(self):
        while not self.stop_event.is_set():
            try:
                data, addr = self.sock.recvfrom(65535)
            except socket.timeout:
                continue
            except OSError:
                break
            self._handle_raw(data, conn=None, addr=addr)

    def _tcp_accept_loop(self):
        ssl_ctx = None
        if self.transport == "tls":
            ssl_ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
            ssl_ctx.load_cert_chain(self.certfile, self.keyfile)
        while not self.stop_event.is_set():
            try:
                conn, addr = self.sock.accept()
            except socket.timeout:
                continue
            except OSError:
                break
            if ssl_ctx:
                try:
                    conn = ssl_ctx.wrap_socket(conn, server_side=True)
                except OSError:
                    conn.close()
                    continue
            conn.settimeout(0.2)
            threading.Thread(target=self._tcp_conn_loop, args=(conn, addr), daemon=True).start()

    def _tcp_conn_loop(self, conn, addr):
        buf = b""
        while not self.stop_event.is_set():
            try:
                chunk = conn.recv(65535)
            except socket.timeout:
                continue
            except OSError:
                break
            if not chunk:
                break
            buf += chunk
            while b"\r\n\r\n" in buf:
                head, rest = buf.split(b"\r\n\r\n", 1)
                m = re.search(rb"(?im)^content-length:\s*(\d+)", head)
                clen = int(m.group(1)) if m else 0
                if len(rest) < clen:
                    break
                msg_bytes = head + b"\r\n\r\n" + rest[:clen]
                buf = rest[clen:]
                self._handle_raw(msg_bytes, conn=conn, addr=addr)
        try:
            conn.close()
        except OSError:
            pass

    def _reply(self, req, code: int, reason: str, extra_headers=(), conn=None, addr=None):
        via = first_hdr(req, "via")
        from_h = first_hdr(req, "from")
        to_h = first_hdr(req, "to")
        if ";tag=" not in to_h.lower():
            to_h = f"{to_h};tag=srvtag1"
        call_id = first_hdr(req, "call-id")
        cseq = first_hdr(req, "cseq")
        lines = [
            f"SIP/2.0 {code} {reason}",
            f"Via: {via}",
            f"From: {from_h}",
            f"To: {to_h}",
            f"Call-ID: {call_id}",
            f"CSeq: {cseq}",
            *extra_headers,
            "Content-Length: 0",
            "",
            "",
        ]
        self._send("\r\n".join(lines).encode("utf-8"), conn=conn, addr=addr)

    def send_notify(self, sub_state: str, body: str = ""):
        with self.lock:
            sub = dict(self.active_sub) if self.active_sub else None
        if not sub:
            return
        sub["cseq"] += 1
        with self.lock:
            if self.active_sub:
                self.active_sub["cseq"] = sub["cseq"]
        proto = self.transport.upper()
        branch = f"z9hG4bK{secrets.token_hex(6)}"
        body_bytes = body.encode("utf-8")
        lines = [
            f"NOTIFY {sub['contact']} SIP/2.0",
            f"Via: SIP/2.0/{proto} 127.0.0.1:{self.port};branch={branch}",
            f"From: {sub['to']}",
            f"To: {sub['from']}",
            f"Call-ID: {sub['call_id']}",
            f"CSeq: {sub['cseq']} NOTIFY",
            f"Contact: <sip:notifier@127.0.0.1:{self.port};transport={self.transport}>",
            "Event: dialog",
            f"Subscription-State: {sub_state}",
        ]
        if body_bytes:
            lines.append("Content-Type: application/dialog-info+xml")
        lines.append(f"Content-Length: {len(body_bytes)}")
        lines.append("")
        lines.append("")
        self._send("\r\n".join(lines).encode("utf-8") + body_bytes)

    def _handle_raw(self, raw: bytes, conn=None, addr=None):
        msg = parse_sip_message(raw)
        if not msg:
            return
        if msg["start_line"].startswith("SIP/2.0"):
            if len(msg["parts"]) >= 2 and msg["parts"][1] == "200" and "NOTIFY" in first_hdr(msg, "cseq"):
                with self.lock:
                    self.events["notify_200_count"] += 1
            return

        method = msg["parts"][0].upper()
        if method == "REGISTER":
            if not verify_digest_auth(msg, "REGISTER", self.nonce):
                with self.lock:
                    self.events["register_challenged"] = True
                self._reply(
                    msg,
                    401,
                    "Unauthorized",
                    [f'WWW-Authenticate: Digest realm="{REALM}", nonce="{self.nonce}", algorithm=MD5'],
                    conn=conn,
                    addr=addr,
                )
                return
            with self.lock:
                self.events["registered"] = True
                self.peer_conn = conn
                self.peer_addr = addr
            contact = first_hdr(msg, "contact")
            self._reply(msg, 200, "OK", [f"Contact: {contact};expires=60"], conn=conn, addr=addr)
            return

        if method == "SUBSCRIBE":
            expires = int(first_hdr(msg, "expires", "600"))
            if expires == 0:
                with self.lock:
                    self.events["unsubscribe_seen"] = True
                self._reply(msg, 200, "OK", ["Expires: 0"], conn=conn, addr=addr)
                return

            if not verify_digest_auth(msg, "SUBSCRIBE", self.nonce):
                with self.lock:
                    self.events["subscribe_challenged"] = True
                self._reply(
                    msg,
                    401,
                    "Unauthorized",
                    [f'WWW-Authenticate: Digest realm="{REALM}", nonce="{self.nonce}", algorithm=MD5'],
                    conn=conn,
                    addr=addr,
                )
                return

            with self.lock:
                need_423 = not self.events["subscribe_423_sent"] and expires < 610
                if need_423:
                    self.events["subscribe_423_sent"] = True
            if need_423:
                self._reply(msg, 423, "Interval Too Brief", ["Min-Expires: 610"], conn=conn, addr=addr)
                return

            contact_raw = first_hdr(msg, "contact")
            m = re.search(r"<([^>]+)>", contact_raw)
            contact_uri = m.group(1) if m else contact_raw
            to_h = first_hdr(msg, "to")
            if ";tag=" not in to_h.lower():
                to_h = f"{to_h};tag=blftag1"
            call_id = first_hdr(msg, "call-id")
            is_refresh = False
            with self.lock:
                if self.active_sub and self.active_sub["call_id"] == call_id:
                    is_refresh = True
                    self.events["refresh_count"] += 1
                else:
                    self.events["subscribe_ok_count"] += 1
                    self.active_sub = {
                        "contact": contact_uri,
                        "from": first_hdr(msg, "from"),
                        "to": to_h,
                        "call_id": call_id,
                        "cseq": 1,
                    }
                self.peer_conn = conn
                self.peer_addr = addr

            # Use short negotiated expiry (3s) so refresh can be verified quickly.
            negotiated_exp = 3
            if not is_refresh:
                # Send early NOTIFY right before 200 OK to exercise early NOTIFY handling.
                self.send_notify(
                    f"active;expires={negotiated_exp}",
                    dialog_xml("101", TENANT, 1, "full"),
                )
            self._reply(
                msg,
                200,
                "OK",
                [
                    f"Contact: <sip:notifier@127.0.0.1:{self.port};transport={self.transport}>",
                    f"Expires: {negotiated_exp}",
                ],
                conn=conn,
                addr=addr,
            )


def generate_self_signed_cert(cert_dir: Path):
    cert = cert_dir / "server.crt"
    key = cert_dir / "server.key"
    subprocess.run(
        [
            "openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes",
            "-keyout", str(key), "-out", str(cert),
            "-days", "1", "-subj", "/CN=127.0.0.1",
            "-addext", "subjectAltName=IP:127.0.0.1",
        ],
        check=True,
        capture_output=True,
    )
    return str(cert), str(key)


def wait_for(predicate, timeout=8.0, step=0.15):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        val = predicate()
        if val:
            return val
        time.sleep(step)
    return None


def stage_baresip_modules(root: Path, module_path: Path) -> Path:
    system_dir = Path(os.environ.get("BARESIP_MODULE_DIR", "/usr/lib/baresip/modules"))
    if not system_dir.is_dir():
        raise FileNotFoundError(f"Baresip module directory not found: {system_dir}")
    staged_modules = root / "modules"
    staged_modules.mkdir()
    for entry in system_dir.iterdir():
        if entry.suffix == ".so" and entry.name != module_path.name:
            (staged_modules / entry.name).symlink_to(entry)
    (staged_modules / module_path.name).symlink_to(module_path.resolve())
    return staged_modules


def run_transport_case(transport: str, module_path: Path, *, aor_user: str = USER, auth_user: str = USER):
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        home = root / "home"
        runtime = root / "runtime"
        baresip_dir = home / ".baresip"
        omarchy_dir = home / ".config/omarchy"
        home.mkdir()
        runtime.mkdir(mode=0o700)
        baresip_dir.mkdir(parents=True)
        omarchy_dir.mkdir(parents=True)

        certfile = keyfile = None
        if transport == "tls":
            certfile, keyfile = generate_self_signed_cert(root)

        srv = LoopbackSipServer(transport, certfile=certfile, keyfile=keyfile)
        srv.start()

        env = dict(os.environ, HOME=str(home), XDG_RUNTIME_DIR=str(runtime))

        def sd(*args):
            proc = subprocess.run(
                [sys.executable, str(DIALER), "speed-dial", *args],
                env=env,
                capture_output=True,
                text=True,
                check=True,
            )
            return json.loads(proc.stdout)

        (omarchy_dir / "sip.json").write_text(json.dumps({
            "extension": aor_user,
            "username": auth_user,
            "server": "127.0.0.1",
            "port": srv.port,
            "transport": transport,
        }), encoding="utf-8")

        sd("set-domain", f"--domain={TENANT}", "--expected-revision=0")
        saved = sd("save", "--name=Reception", "--number=101", "--watch", "--expected-revision=1")
        entry_id = saved["entry"]["id"]

        (baresip_dir / "accounts").write_text(
            f"<sip:{aor_user}@127.0.0.1:{srv.port};transport={transport}>;"
            f"auth_user={auth_user};auth_pass={PASSWORD};regint=60\n",
            encoding="utf-8",
        )
        staged_modules = stage_baresip_modules(root, module_path)
        tls_cfg = f"sip_cafile {certfile}\nsip_verify_server no\n" if transport == "tls" else ""
        (baresip_dir / "config").write_text(
            f"net_interface 127.0.0.1\n"
            f"sip_listen 127.0.0.1:0\n"
            f"{tls_cfg}"
            f"module_path {staged_modules}\n"
            f"module account.so\n"
            f"module_app {module_path.name}\n"
            f"module aubridge.so\n"
            f"audio_source aubridge,test\n"
            f"audio_player aubridge,test\n"
            f"audio_alert aubridge,test\n",
            encoding="utf-8",
        )

        proc = subprocess.Popen(
            ["baresip", "-f", str(baresip_dir)],
            env=env,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        try:
            assert wait_for(lambda: sd("list")["entries"][0]["state"] == "free"), (
                f"[{transport}] expected initial free state after early NOTIFY"
            )
            assert srv.events["register_challenged"] and srv.events["registered"]
            assert srv.events["subscribe_challenged"] and srv.events["subscribe_423_sent"]

            # Partial early -> Ringing
            srv.send_notify("active;expires=3", dialog_xml("101", TENANT, 2, "partial", [("d1", "early")]))
            assert wait_for(lambda: sd("list")["entries"][0]["state"] == "ringing"), (
                f"[{transport}] expected ringing"
            )

            # Partial confirmed -> Busy
            srv.send_notify("active;expires=3", dialog_xml("101", TENANT, 3, "partial", [("d2", "confirmed")]))
            assert wait_for(lambda: sd("list")["entries"][0]["state"] == "busy"), (
                f"[{transport}] expected busy"
            )

            # Wait for automatic refresh before 3s expiry
            assert wait_for(lambda: srv.events["refresh_count"] >= 1, timeout=6.0), (
                f"[{transport}] expected SUBSCRIBE refresh"
            )

            # Tenant mismatch NOTIFY -> Unknown
            srv.send_notify("active;expires=3", dialog_xml("101", WRONG_TENANT, 4, "full"))
            assert wait_for(lambda: sd("list")["entries"][0]["state"] == "unknown"), (
                f"[{transport}] expected unknown on tenant mismatch"
            )

            # Terminated(deactivated) -> clears state then reconnects with fresh subscription
            prev_subs = srv.events["subscribe_ok_count"]
            srv.send_notify("terminated;reason=deactivated")
            assert wait_for(lambda: srv.events["subscribe_ok_count"] > prev_subs, timeout=6.0), (
                f"[{transport}] expected reconnect subscription after deactivation"
            )
            assert wait_for(lambda: sd("list")["entries"][0]["state"] == "free"), (
                f"[{transport}] expected free after reconnect"
            )

            # Remove watch -> expiry-zero unsubscribe
            sd("save", "--id", entry_id, "--name", "Reception", "--number", "101",
               "--no-watch", "--expected-revision", "2")
            assert wait_for(lambda: srv.events["unsubscribe_seen"], timeout=5.0), (
                f"[{transport}] expected expiry-0 unsubscribe on watch removal"
            )
        finally:
            proc.terminate()
            try:
                proc.wait(timeout=3)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait()
            srv.stop()


def main():
    parser = argparse.ArgumentParser(description="Loopback BLF verification over UDP, TCP, and TLS")
    parser.add_argument(
        "--module",
        default="/tmp/omarchy-blf-build/omarchy_blf.so",
        help="Path to compiled omarchy_blf.so",
    )
    args = parser.parse_args()

    if not shutil.which("baresip"):
        print("Error: baresip binary not found in PATH", file=sys.stderr)
        return 2
    module_path = Path(args.module).resolve()
    if not module_path.is_file():
        print(f"Error: BLF module not found at {module_path}", file=sys.stderr)
        return 2

    transports = ["udp", "tcp"]
    if shutil.which("openssl"):
        transports.append("tls")
    else:
        print("Warning: openssl not found; skipping TLS loopback case", file=sys.stderr)

    for transport in transports:
        run_transport_case(transport, module_path)
        print(f"BLF loopback passed ({transport})")

    # Distinct extension (AOR user) vs auth username case
    run_transport_case("udp", module_path, aor_user="1001", auth_user=USER)
    print("BLF loopback passed (udp, distinct extension vs auth user)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
