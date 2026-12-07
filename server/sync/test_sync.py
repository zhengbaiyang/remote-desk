"""Unit and integration tests for RemoteDesk Sync Service."""

from __future__ import annotations

import io
import json
import os
import shutil
import socket
import ssl
import subprocess
import sys
import tempfile
import threading
import time
import unittest
import urllib.error
import urllib.request

SYNC_DIR = os.path.dirname(os.path.abspath(__file__))
if SYNC_DIR not in sys.path:
    sys.path.insert(0, SYNC_DIR)

from app import SyncHttpServer, SyncRequestHandler, SyncServerConfig, create_server  # noqa: E402
from security import RateLimiter  # noqa: E402
from storage import SyncDatabase  # noqa: E402


class _FakeSocket:
    def __init__(self, raw_request: bytes) -> None:
        self._rfile = io.BytesIO(raw_request)
        self.written = io.BytesIO()

    def makefile(self, mode: str, *args: object, **kwargs: object) -> io.BytesIO:
        if "r" in mode:
            return self._rfile
        return self.written

    def sendall(self, data: bytes) -> None:
        self.written.write(data)

    def close(self) -> None:
        pass


class _InProcessApp:
    """Exercises SyncRequestHandler without binding a TCP socket (sandbox-safe)."""

    def __init__(self, db: SyncDatabase, cfg: SyncServerConfig) -> None:
        self.db = db
        self.cfg = cfg
        self.rate_limiter = RateLimiter()

    def request(
        self,
        method: str,
        path: str,
        body: dict[str, object] | None = None,
        token: str | None = None,
    ) -> tuple[int, dict[str, object]]:
        payload = b"" if body is None else json.dumps(body).encode("utf-8")
        headers = [
            f"{method} {path} HTTP/1.1",
            "Host: 127.0.0.1",
            "Connection: close",
        ]
        if body is not None:
            headers.append("Content-Type: application/json")
            headers.append(f"Content-Length: {len(payload)}")
        if token is not None:
            headers.append(f"Authorization: Bearer {token}")
        raw_req = ("\r\n".join(headers) + "\r\n\r\n").encode("utf-8") + payload
        sock = _FakeSocket(raw_req)

        # Invoke BaseHTTPRequestHandler directly against _FakeSocket.
        handler = SyncRequestHandler.__new__(SyncRequestHandler)
        handler.connection = sock  # type: ignore[assignment]
        handler.rfile = sock.makefile("rb")
        handler.wfile = sock.makefile("wb")
        handler.client_address = ("127.0.0.1", 50000)
        handler.server = self  # type: ignore[assignment]
        handler.close_connection = True
        handler.handle_one_request()

        raw_resp = sock.written.getvalue()
        head, _, resp_body = raw_resp.partition(b"\r\n\r\n")
        status_line = head.split(b"\r\n", 1)[0].decode("ascii")
        status_code = int(status_line.split(" ")[1])
        return status_code, json.loads(resp_body.decode("utf-8"))


class SyncServiceTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.cfg = SyncServerConfig(
            host="127.0.0.1",
            port=0,
            data_dir=self._tmp.name,
            public_host="203.0.113.10",
            easytier_port=11010,
            easytier_ws_port=11011,
            easytier_network_prefix="rdtest",
            invite_code="INVITE-2026",
        )
        self.server = None
        self.base_url = None
        self.in_proc = None
        try:
            self.server, self.db = create_server(self.cfg)
            port = self.server.server_address[1]
            self.base_url = f"http://127.0.0.1:{port}"
            self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
            self.thread.start()
            # Probe whether outbound loopback connect is permitted in this environment.
            with urllib.request.urlopen(self.base_url + "/api/v1/health", timeout=2) as _:
                pass
        except (PermissionError, urllib.error.URLError):
            if self.server is not None:
                self.server.shutdown()
                self.server.server_close()
                self.server = None
                self.db.close()
            # Windows sandbox disallows outbound loopback connect; run handler directly in-process.
            self.db = SyncDatabase(os.path.join(self._tmp.name, "sync.db"))
            self.db.seed_env_invite_code(self.cfg.invite_code)
            self.in_proc = _InProcessApp(self.db, self.cfg)

    def tearDown(self) -> None:
        if self.server is not None:
            self.server.shutdown()
            self.server.server_close()
        self.db.close()
        self._tmp.cleanup()

    def _request(
        self,
        method: str,
        path: str,
        body: dict[str, object] | None = None,
        token: str | None = None,
    ) -> tuple[int, dict[str, object]]:
        if self.in_proc is not None:
            return self.in_proc.request(method, path, body, token)
        assert self.base_url is not None
        data = None if body is None else json.dumps(body).encode("utf-8")
        headers: dict[str, str] = {}
        if data is not None:
            headers["Content-Type"] = "application/json"
        if token is not None:
            headers["Authorization"] = f"Bearer {token}"
        req = urllib.request.Request(self.base_url + path, data=data, headers=headers, method=method)
        try:
            with urllib.request.urlopen(req, timeout=5) as resp:
                return resp.status, json.loads(resp.read().decode("utf-8"))
        except urllib.error.HTTPError as err:
            return err.code, json.loads(err.read().decode("utf-8"))

    def test_health_and_invite_registration_isolation(self) -> None:
        status, health = self._request("GET", "/api/v1/health")
        self.assertEqual(200, status)
        self.assertTrue(health["ok"])
        self.assertEqual("invite", health["registrationMode"])

        # Missing or wrong invite code rejected with 403.
        status, err = self._request(
            "POST",
            "/api/v1/auth/register",
            {"username": "alice", "password": "password123", "inviteCode": "WRONG"},
        )
        self.assertEqual(403, status)
        self.assertEqual("INVALID_INVITE", err["error"])

        # Register user A with valid invite code.
        status, reg_a = self._request(
            "POST",
            "/api/v1/auth/register",
            {"username": "Alice_01", "password": "password123", "inviteCode": "INVITE-2026"},
        )
        self.assertEqual(201, status)
        token_a = str(reg_a["token"])
        mesh_a = reg_a["meshConfig"]
        self.assertTrue(str(mesh_a["networkName"]).startswith("rdtest-"))
        self.assertEqual("tcp://203.0.113.10:11010", mesh_a["peerUrl"])
        self.assertEqual("ws://203.0.113.10:11011", mesh_a["fallbackWsUrl"])
        self.assertEqual(32, len(str(mesh_a["networkSecret"])))
        self.assertEqual(64, len(str(mesh_a["agentAuthKey"])))

        # Duplicate username (case-insensitive) rejected with 409.
        status, dup = self._request(
            "POST",
            "/api/v1/auth/register",
            {"username": "alice_01", "password": "password123", "inviteCode": "INVITE-2026"},
        )
        self.assertEqual(409, status)
        self.assertEqual("USERNAME_EXISTS", dup["error"])

        # Register user B and verify distinct isolated EasyTier network.
        status, reg_b = self._request(
            "POST",
            "/api/v1/auth/register",
            {"username": "Bob_02", "password": "password456", "inviteCode": "INVITE-2026"},
        )
        self.assertEqual(201, status)
        token_b = str(reg_b["token"])
        mesh_b = reg_b["meshConfig"]
        self.assertNotEqual(mesh_a["networkName"], mesh_b["networkName"])
        self.assertNotEqual(mesh_a["networkSecret"], mesh_b["networkSecret"])
        self.assertNotEqual(mesh_a["agentAuthKey"], mesh_b["agentAuthKey"])

        # Wrong password rejected (401), correct login succeeds and returns same meshConfig.
        status, _ = self._request("POST", "/api/v1/auth/login", {"username": "alice_01", "password": "badpassword"})
        self.assertEqual(401, status)

        status, login_a = self._request(
            "POST",
            "/api/v1/auth/login",
            {"username": "alice_01", "password": "password123"},
        )
        self.assertEqual(200, status)
        self.assertEqual(mesh_a, login_a["meshConfig"])

        # Logout invalidates token.
        token_login_a = str(login_a["token"])
        status, _ = self._request("POST", "/api/v1/auth/logout", {}, token=token_login_a)
        self.assertEqual(200, status)
        status, _ = self._request("GET", "/api/v1/account/profile", token=token_login_a)
        self.assertEqual(401, status)

        # Device checkin allocates .2 then .3 deterministically and preserves across checkins.
        status, chk1 = self._request(
            "POST",
            "/api/v1/devices/checkin",
            {
                "deviceKey": "dev-dorm-pc",
                "name": "Dorm Desktop",
                "hostname": "DORM-PC",
                "lanIpv4": "192.168.1.50",
                "sunshineReady": True,
                "gpuEncoder": "NVENC",
            },
            token=token_a,
        )
        self.assertEqual(200, status)
        self.assertEqual("10.126.126.2", chk1["device"]["virtualIpv4"])
        self.assertTrue(chk1["device"]["isOnline"])

        status, chk2 = self._request(
            "POST",
            "/api/v1/devices/checkin",
            {
                "deviceKey": "dev-laptop",
                "name": "Class Laptop",
                "hostname": "LAPTOP",
                "sunshineReady": False,
            },
            token=token_a,
        )
        self.assertEqual(200, status)
        self.assertEqual("10.126.126.3", chk2["device"]["virtualIpv4"])

        # Repeat checkin preserves existing IPv4.
        status, chk1_repeat = self._request(
            "POST",
            "/api/v1/devices/checkin",
            {
                "deviceKey": "dev-dorm-pc",
                "name": "Dorm Desktop",
                "hostname": "DORM-PC",
                "sunshineReady": True,
            },
            token=token_a,
        )
        self.assertEqual(200, status)
        self.assertEqual("10.126.126.2", chk1_repeat["device"]["virtualIpv4"])

        # Cross-user isolation: User B sees 0 devices and cannot rename/delete User A's device.
        status, list_b = self._request("GET", "/api/v1/devices", token=token_b)
        self.assertEqual(200, status)
        self.assertEqual([], list_b["devices"])

        dev1_id = str(chk1["device"]["id"])
        status, _ = self._request("PATCH", f"/api/v1/devices/{dev1_id}", {"name": "Hacked"}, token=token_b)
        self.assertEqual(404, status)
        status, _ = self._request("DELETE", f"/api/v1/devices/{dev1_id}", token=token_b)
        self.assertEqual(404, status)

        # User A renames & deletes device 1, freeing 10.126.126.2 for next device.
        status, renamed = self._request("PATCH", f"/api/v1/devices/{dev1_id}", {"name": "Main PC"}, token=token_a)
        self.assertEqual(200, status)
        self.assertEqual("Main PC", renamed["device"]["name"])

        # Subsequent periodic checkin with original hostname must preserve the custom renamed name.
        status, chk1_after_rename = self._request(
            "POST",
            "/api/v1/devices/checkin",
            {
                "deviceKey": "dev-dorm-pc",
                "name": "DORM-PC",
                "hostname": "DORM-PC",
                "sunshineReady": True,
            },
            token=token_a,
        )
        self.assertEqual(200, status)
        self.assertEqual("Main PC", chk1_after_rename["device"]["name"])

        status, _ = self._request("DELETE", f"/api/v1/devices/{dev1_id}", token=token_a)
        self.assertEqual(200, status)

        status, chk3 = self._request(
            "POST",
            "/api/v1/devices/checkin",
            {"deviceKey": "dev-new-box", "name": "New Box", "hostname": "NEW-BOX"},
            token=token_a,
        )
        self.assertEqual(200, status)
        self.assertEqual("10.126.126.2", chk3["device"]["virtualIpv4"])

    def test_rate_limiter_blocks_after_threshold(self) -> None:
        limiter = RateLimiter(max_attempts=3, window_seconds=60)
        for _ in range(2):
            limiter.record_failure("1.2.3.4")
            self.assertFalse(limiter.is_blocked("1.2.3.4"))
        limiter.record_failure("1.2.3.4")
        self.assertTrue(limiter.is_blocked("1.2.3.4"))
        limiter.clear("1.2.3.4")
        self.assertFalse(limiter.is_blocked("1.2.3.4"))

    def test_remote_session_exclusivity_and_device_status(self) -> None:
        status, reg = self._request(
            "POST",
            "/api/v1/auth/register",
            {"username": "SessionOwner", "password": "password123", "inviteCode": "INVITE-2026"},
        )
        self.assertEqual(201, status)
        token = str(reg["token"])

        for key, name in [("dev-a", "PC-A"), ("dev-b", "PC-B"), ("dev-c", "PC-C")]:
            s, _ = self._request(
                "POST",
                "/api/v1/devices/checkin",
                {"deviceKey": key, "name": name, "hostname": name, "sunshineReady": True},
                token=token,
            )
            self.assertEqual(200, s)

        # A acquires lock on B
        status, acq = self._request(
            "POST",
            "/api/v1/sessions/acquire",
            {"sessionId": "sess-1", "controllerDeviceKey": "dev-a", "targetDeviceKey": "dev-b"},
            token=token,
        )
        self.assertEqual(200, status)
        self.assertTrue(acq["ok"])
        by_key = {d["deviceKey"]: d for d in acq["devices"]}
        self.assertEqual("controlled", by_key["dev-b"]["remoteControlState"])
        self.assertEqual("dev-a", by_key["dev-b"]["controlledByDeviceKey"])
        self.assertEqual("PC-A", by_key["dev-b"]["controlledByDeviceName"])
        self.assertEqual("controlling", by_key["dev-a"]["remoteControlState"])
        self.assertEqual("dev-b", by_key["dev-a"]["controllingTargetDeviceKey"])
        self.assertEqual("idle", by_key["dev-c"]["remoteControlState"])

        # Same sessionId heartbeat/re-acquire succeeds
        status, hb = self._request(
            "POST",
            "/api/v1/sessions/heartbeat",
            {"sessionId": "sess-1", "controllerDeviceKey": "dev-a", "targetDeviceKey": "dev-b"},
            token=token,
        )
        self.assertEqual(200, status)
        self.assertTrue(hb["ok"])

        # C trying to control B -> 409 TARGET_BEING_CONTROLLED
        status, err_b = self._request(
            "POST",
            "/api/v1/sessions/acquire",
            {"sessionId": "sess-2", "controllerDeviceKey": "dev-c", "targetDeviceKey": "dev-b"},
            token=token,
        )
        self.assertEqual(409, status)
        self.assertEqual("TARGET_BEING_CONTROLLED", err_b["error"])

        # C trying to control A (which is currently controlling B) -> 409 TARGET_IS_CONTROLLING
        status, err_a = self._request(
            "POST",
            "/api/v1/sessions/acquire",
            {"sessionId": "sess-3", "controllerDeviceKey": "dev-c", "targetDeviceKey": "dev-a"},
            token=token,
        )
        self.assertEqual(409, status)
        self.assertEqual("TARGET_IS_CONTROLLING", err_a["error"])

        # B trying to control A -> 409 TARGET_IS_CONTROLLING
        status, err_ba = self._request(
            "POST",
            "/api/v1/sessions/acquire",
            {"sessionId": "sess-4", "controllerDeviceKey": "dev-b", "targetDeviceKey": "dev-a"},
            token=token,
        )
        self.assertEqual(409, status)
        self.assertEqual("TARGET_IS_CONTROLLING", err_ba["error"])

        # Release returns both A and B to idle, and C can now acquire B
        status, rel = self._request(
            "POST",
            "/api/v1/sessions/release",
            {"sessionId": "sess-1", "controllerDeviceKey": "dev-a"},
            token=token,
        )
        self.assertEqual(200, status)
        by_key_after = {d["deviceKey"]: d for d in rel["devices"]}
        self.assertEqual("idle", by_key_after["dev-a"]["remoteControlState"])
        self.assertEqual("idle", by_key_after["dev-b"]["remoteControlState"])

        status, acq_c = self._request(
            "POST",
            "/api/v1/sessions/acquire",
            {"sessionId": "sess-5", "controllerDeviceKey": "dev-c", "targetDeviceKey": "dev-b"},
            token=token,
        )
        self.assertEqual(200, status)
        self.assertTrue(acq_c["ok"])

    def test_controller_checkin_excluded_from_controllable_devices_and_deduplicated(self) -> None:
        status, health = self._request("GET", "/api/v1/health")
        self.assertEqual(200, status)
        self.assertTrue(health.get("supportsControllerNodes"))

        status, reg = self._request(
            "POST",
            "/api/v1/auth/register",
            {"username": "MobileOwner", "password": "password123", "inviteCode": "INVITE-2026"},
        )
        self.assertEqual(201, status)
        token = str(reg["token"])

        # Desktop host checks in -> controllable host at 10.126.126.2
        status, host_chk = self._request(
            "POST",
            "/api/v1/devices/checkin",
            {
                "deviceKey": "dev-mac-1",
                "name": "Mac Studio",
                "hostname": "Mac-Studio.local",
                "lanIpv4": "10.115.136.10",
                "sunshineReady": True,
                "osVersion": "macOS 26.5.0 (arm64)",
                "controllable": True,
                "deviceRole": "host",
            },
            token=token,
        )
        self.assertEqual(200, status)
        self.assertEqual("10.126.126.2", host_chk["device"]["virtualIpv4"])
        self.assertTrue(host_chk["device"]["controllable"])
        self.assertEqual("host", host_chk["device"]["deviceRole"])

        # iPhone checks in via dedicated /api/v1/controllers/checkin
        status, ios_chk = self._request(
            "POST",
            "/api/v1/controllers/checkin",
            {
                "deviceKey": "ios-key-1",
                "name": "iPhone",
                "hostname": "iPhone",
                "lanIpv4": "10.115.136.86",
                "sunshineReady": False,
                "osVersion": "iOS 27.2.1 (arm64)",
            },
            token=token,
        )
        self.assertEqual(200, status)
        self.assertEqual("10.126.126.254", ios_chk["device"]["virtualIpv4"])
        self.assertFalse(ios_chk["device"]["controllable"])
        self.assertEqual("controller", ios_chk["device"]["deviceRole"])
        # Returned controllable list must ONLY include Mac Studio, never iPhone
        self.assertEqual(["dev-mac-1"], [d["deviceKey"] for d in ios_chk["devices"]])

        # Legacy mobile client calling /api/v1/devices/checkin is also classified as controller-only
        status, android_chk = self._request(
            "POST",
            "/api/v1/devices/checkin",
            {
                "deviceKey": "android-key-1",
                "name": "Pixel 10",
                "hostname": "Pixel-10",
                "lanIpv4": "10.115.136.90",
                "sunshineReady": False,
                "osVersion": "Android 16 (arm64-v8a)",
            },
            token=token,
        )
        self.assertEqual(200, status)
        self.assertEqual("10.126.126.253", android_chk["device"]["virtualIpv4"])
        self.assertFalse(android_chk["device"]["controllable"])
        self.assertEqual("controller", android_chk["device"]["deviceRole"])
        self.assertEqual(["dev-mac-1"], [d["deviceKey"] for d in android_chk["devices"]])

        # GET /api/v1/devices returns only controllable desktop hosts
        status, dev_list = self._request("GET", "/api/v1/devices", token=token)
        self.assertEqual(200, status)
        self.assertEqual(["dev-mac-1"], [d["deviceKey"] for d in dev_list["devices"]])

        # Age iPhone row past ONLINE_TTL_SECONDS, then reinstall with new deviceKey on same LAN IP
        with self.db._lock:
            self.db._conn.execute(
                "UPDATE devices SET last_seen_at = last_seen_at - 300 WHERE device_key = ?",
                ("ios-key-1",),
            )
            self.db._conn.commit()

        status, ios_reinstall = self._request(
            "POST",
            "/api/v1/controllers/checkin",
            {
                "deviceKey": "ios-key-2-after-reinstall",
                "name": "iPhone",
                "hostname": "iPhone",
                "lanIpv4": "10.115.136.86",
                "sunshineReady": False,
                "osVersion": "iOS 27.2.1 (arm64)",
            },
            token=token,
        )
        self.assertEqual(200, status)
        # Reused the exact same virtual IP & row instead of allocating a duplicate!
        self.assertEqual("10.126.126.254", ios_reinstall["device"]["virtualIpv4"])
        self.assertEqual(ios_chk["device"]["id"], ios_reinstall["device"]["id"])

        # includeControllers=1 confirms no duplicate iPhone row was created
        status, all_nodes = self._request("GET", "/api/v1/devices?includeControllers=1", token=token)
        self.assertEqual(200, status)
        self.assertEqual(3, len(all_nodes["devices"]))

        # Deleting a device returns updated devices list and permanently deletes it
        mac_id = str(host_chk["device"]["id"])
        status, del_resp = self._request("DELETE", f"/api/v1/devices/{mac_id}", token=token)
        self.assertEqual(200, status)
        self.assertTrue(del_resp["ok"])
        self.assertEqual([], del_resp["devices"])

        status, del_again = self._request("DELETE", f"/api/v1/devices/{mac_id}", token=token)
        self.assertEqual(404, status)
        self.assertEqual("DEVICE_NOT_FOUND", del_again["error"])

    def test_legacy_db_migration_hides_existing_mobile_rows_and_allows_deletion(self) -> None:
        import sqlite3
        import time

        legacy_dir = tempfile.TemporaryDirectory()
        self.addCleanup(legacy_dir.cleanup)
        db_path = os.path.join(legacy_dir.name, "legacy.db")

        # Create a v1.0 schema without controllable / device_role columns
        conn = sqlite3.connect(db_path)
        now_ts = int(time.time())
        conn.executescript(
            """
            CREATE TABLE users (
                id TEXT PRIMARY KEY,
                username TEXT NOT NULL,
                username_lower TEXT NOT NULL UNIQUE,
                password_salt TEXT NOT NULL,
                password_hash TEXT NOT NULL,
                easytier_network_name TEXT NOT NULL UNIQUE,
                easytier_network_secret TEXT NOT NULL,
                agent_auth_key TEXT NOT NULL,
                created_at INTEGER NOT NULL
            );
            CREATE TABLE sessions (
                token_hash TEXT PRIMARY KEY,
                user_id TEXT NOT NULL,
                created_at INTEGER NOT NULL,
                expires_at INTEGER NOT NULL
            );
            CREATE TABLE devices (
                id TEXT PRIMARY KEY,
                user_id TEXT NOT NULL,
                device_key TEXT NOT NULL,
                name TEXT NOT NULL,
                hostname TEXT NOT NULL,
                virtual_ipv4 TEXT NOT NULL,
                lan_ipv4 TEXT,
                lan_ipv6 TEXT,
                sunshine_ready INTEGER NOT NULL DEFAULT 0,
                sunshine_port INTEGER NOT NULL DEFAULT 47989,
                agent_port INTEGER NOT NULL DEFAULT 47999,
                security_pin_required INTEGER NOT NULL DEFAULT 0,
                gpu_encoder TEXT,
                os_version TEXT,
                last_seen_at INTEGER NOT NULL,
                created_at INTEGER NOT NULL
            );
            CREATE TABLE invite_codes (
                code_hash TEXT PRIMARY KEY,
                label TEXT NOT NULL,
                max_uses INTEGER NOT NULL DEFAULT 0,
                used_count INTEGER NOT NULL DEFAULT 0,
                created_at INTEGER NOT NULL
            );
            CREATE TABLE remote_sessions (
                id TEXT PRIMARY KEY,
                user_id TEXT NOT NULL,
                controller_device_key TEXT NOT NULL,
                target_device_key TEXT NOT NULL,
                started_at INTEGER NOT NULL,
                last_heartbeat_at INTEGER NOT NULL
            );
            """
        )
        conn.execute(
            "INSERT INTO users VALUES ('u1','owner','owner','00','00','rd-u1','sec','auth',?)",
            (now_ts,),
        )
        conn.execute(
            "INSERT INTO devices VALUES ('d-win','u1','k-win','Gaming PC','WIN','10.126.126.2','10.0.0.2',NULL,1,47989,47999,0,'NVENC','Microsoft Windows NT 10.0',?,?)",
            (now_ts, now_ts),
        )
        for idx, ip in enumerate(["10.126.126.6", "10.126.126.7", "10.126.126.8"], start=1):
            conn.execute(
                "INSERT INTO devices VALUES (?,?,?,'iPhone','iPhone',?,'10.115.136.86',NULL,0,47989,47999,0,NULL,'iOS 27.2.1 (arm64)',?,?)",
                (f"d-ios-{idx}", "u1", f"k-ios-{idx}", ip, now_ts - 600, now_ts - 600),
            )
        conn.commit()
        conn.close()

        migrated_db = SyncDatabase(db_path)
        self.addCleanup(migrated_db.close)

        controllable_devices, _ = migrated_db.list_devices("u1")
        self.assertEqual(["d-win"], [d["id"] for d in controllable_devices])

        # Legacy iPhone rows can still be explicitly deleted by id or device_key
        remaining, _ = migrated_db.delete_device("u1", "d-ios-1")
        self.assertEqual(["d-win"], [d["id"] for d in remaining])
        remaining, _ = migrated_db.delete_device("u1", "k-ios-2")
        self.assertEqual(["d-win"], [d["id"] for d in remaining])

    def test_tls_handshake_runs_in_worker_thread_with_timeout_and_bounded_slots(self) -> None:
        class _FakeTlsSocket:
            def __init__(self, raw_sock: object, handshake_exc: BaseException | None) -> None:
                self.raw_sock = raw_sock
                self.handshake_exc = handshake_exc
                self.handshake_called = False
                self.timeout: float | None = None
                self.closed = False

            def settimeout(self, value: float | None) -> None:
                self.timeout = value

            def do_handshake(self) -> None:
                self.handshake_called = True
                if self.handshake_exc is not None:
                    raise self.handshake_exc

            def shutdown(self, _how: int) -> None:
                pass

            def close(self) -> None:
                self.closed = True

        class _FakeRawSocket:
            def __init__(self) -> None:
                self.timeouts: list[float | None] = []
                self.closed = False
                self.shutdown_called = False

            def settimeout(self, value: float | None) -> None:
                self.timeouts.append(value)

            def shutdown(self, _how: int) -> None:
                self.shutdown_called = True

            def close(self) -> None:
                self.closed = True

        class _FakeSslContext:
            def __init__(self, handshake_exc: BaseException | None = None) -> None:
                self.handshake_exc = handshake_exc
                self.wrap_calls: list[tuple[object, bool, bool]] = []
                self.wrapped: list[_FakeTlsSocket] = []

            def wrap_socket(
                self,
                sock: object,
                *,
                server_side: bool = False,
                do_handshake_on_connect: bool = True,
            ) -> _FakeTlsSocket:
                self.wrap_calls.append((sock, server_side, do_handshake_on_connect))
                wrapped = _FakeTlsSocket(sock, self.handshake_exc)
                self.wrapped.append(wrapped)
                return wrapped

        # 1. Server construction keeps listening socket unwrapped and raises backlog.
        fake_ctx = _FakeSslContext()
        srv = SyncHttpServer(
            ("127.0.0.1", 0),
            SyncRequestHandler,
            self.db,
            self.cfg,
            RateLimiter(),
            ssl_context=fake_ctx,  # type: ignore[arg-type]
            tls_handshake_timeout=2.5,
            socket_timeout=7.5,
            max_connections=1,
        )
        try:
            self.assertEqual([], fake_ctx.wrap_calls)
            self.assertGreaterEqual(srv.request_queue_size, 64)
            self.assertNotIsInstance(srv.socket, ssl.SSLSocket)

            # 2. Failed/stalled TLS handshakes run with timeout, do_handshake_on_connect=False, and close cleanly.
            for exc in (TimeoutError("timed out"), ssl.SSLError("bad clienthello")):
                ctx_err = _FakeSslContext(handshake_exc=exc)
                srv.ssl_context = ctx_err  # type: ignore[assignment]
                raw = _FakeRawSocket()
                srv.process_request_thread(raw, ("127.0.0.1", 50001))  # type: ignore[arg-type]
                self.assertEqual([2.5], raw.timeouts)
                self.assertEqual([(raw, True, False)], ctx_err.wrap_calls)
                self.assertTrue(ctx_err.wrapped[0].handshake_called)
                self.assertTrue(ctx_err.wrapped[0].closed)

            # 3. Bounded concurrency rejects excess connections immediately and releases slot when done.
            entered = threading.Event()
            release = threading.Event()
            srv.ssl_context = None

            def _blocking_finish(_req: object, _addr: object) -> None:
                entered.set()
                release.wait(timeout=3)

            srv.finish_request = _blocking_finish  # type: ignore[method-assign]
            first_sock = _FakeRawSocket()
            second_sock = _FakeRawSocket()
            srv.process_request(first_sock, ("127.0.0.1", 50002))  # type: ignore[arg-type]
            self.assertTrue(entered.wait(timeout=2))

            srv.process_request(second_sock, ("127.0.0.1", 50003))  # type: ignore[arg-type]
            self.assertTrue(second_sock.closed)

            release.set()
            deadline = time.monotonic() + 2.0
            while time.monotonic() < deadline and not first_sock.closed:
                time.sleep(0.01)
            self.assertTrue(first_sock.closed)

            # Slot is released so a subsequent connection can proceed.
            entered.clear()
            third_sock = _FakeRawSocket()
            srv.process_request(third_sock, ("127.0.0.1", 50004))  # type: ignore[arg-type]
            self.assertTrue(entered.wait(timeout=2))
            deadline = time.monotonic() + 2.0
            while time.monotonic() < deadline and not third_sock.closed:
                time.sleep(0.01)
            self.assertTrue(third_sock.closed)
        finally:
            srv.server_close()

    def test_stalled_tcp_client_does_not_block_https_health(self) -> None:
        if self.in_proc is not None:
            self.skipTest("Loopback TCP connections are not permitted in this sandbox.")
        openssl = shutil.which("openssl")
        if openssl is None:
            self.skipTest("openssl binary is required for end-to-end TLS test.")

        with tempfile.TemporaryDirectory() as tls_dir:
            cert_path = os.path.join(tls_dir, "tls.crt")
            key_path = os.path.join(tls_dir, "tls.key")
            subprocess.run(
                [
                    openssl,
                    "req",
                    "-x509",
                    "-newkey",
                    "rsa:2048",
                    "-nodes",
                    "-keyout",
                    key_path,
                    "-out",
                    cert_path,
                    "-days",
                    "1",
                    "-subj",
                    "/CN=127.0.0.1",
                ],
                check=True,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )

            tls_cfg = SyncServerConfig(
                host="127.0.0.1",
                port=0,
                data_dir=tls_dir,
                public_host="127.0.0.1",
                easytier_port=11010,
                easytier_ws_port=11011,
                easytier_network_prefix="rdtest",
                invite_code="INVITE-2026",
                tls_cert_path=cert_path,
                tls_key_path=key_path,
            )
            tls_srv, tls_db = create_server(tls_cfg)
            tls_srv.tls_handshake_timeout = 0.5
            port = tls_srv.server_address[1]
            thread = threading.Thread(target=tls_srv.serve_forever, daemon=True)
            thread.start()

            stalled_sock = None
            try:
                try:
                    stalled_sock = socket.create_connection(("127.0.0.1", port), timeout=2.0)
                except PermissionError:
                    self.skipTest("Loopback TCP connections are not permitted in this sandbox.")

                # Keep stalled_sock open without sending ClientHello, then verify HTTPS health responds fast.
                client_ctx = ssl._create_unverified_context()
                req = urllib.request.Request(f"https://127.0.0.1:{port}/api/v1/health", method="GET")
                started = time.monotonic()
                with urllib.request.urlopen(req, timeout=2.0, context=client_ctx) as resp:
                    status = resp.status
                    payload = json.loads(resp.read().decode("utf-8"))
                elapsed = time.monotonic() - started

                self.assertEqual(200, status)
                self.assertTrue(payload["ok"])
                self.assertLess(elapsed, 2.0)
            finally:
                if stalled_sock is not None:
                    stalled_sock.close()
                tls_srv.shutdown()
                tls_srv.server_close()
                tls_db.close()


if __name__ == "__main__":
    unittest.main()
