#!/usr/bin/env python3
"""Exercise scripts/acs.py against a throwaway GenieACS NBI.

The queue logic is shared by the Unix scripts and the Windows port, so this is
the one test that guards it:

    python3 scripts/tests/acs-test.py

No Docker, no admin, no box. It starts an HTTP server in a thread, runs the real
CLI as a subprocess, and checks the requests it made.
"""

from __future__ import annotations

import json
import subprocess
import sys
import threading
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlparse

ROOT = Path(__file__).resolve().parent.parent.parent
ACS = ROOT / "scripts" / "acs.py"

DEVICES = [
    {"_id": "old-device", "_lastInform": "2025-01-01T00:00:00Z"},
    {"_id": "dev-1", "_lastInform": "2026-06-01T00:00:00Z"},
    {"_id": "mid-device", "_lastInform": "2026-01-01T00:00:00Z"},
]

STATE: dict[str, object] = {}


def reset_state() -> None:
    STATE.clear()
    STATE.update(
        log=[],
        deleted=[],
        posted=[],
        puts={},
        tasks=[{"_id": "task-1"}, {"_id": "task-2"}],
    )


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args: object) -> None:
        pass

    def _send(self, payload: object, code: int = 200) -> None:
        body = json.dumps(payload).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _log(self, method: str) -> None:
        STATE["log"].append(f"{method} {self.path}")

    def do_GET(self) -> None:  # noqa: N802 (http.server API)
        self._log("GET")
        path = urlparse(self.path).path
        if path == "/devices/":
            self._send(DEVICES)
        elif path == "/tasks/":
            self._send(STATE["tasks"])
        else:
            self._send({}, 404)

    def do_DELETE(self) -> None:  # noqa: N802
        self._log("DELETE")
        task = urlparse(self.path).path.rsplit("/", 1)[-1]
        STATE["deleted"].append(task)
        self._send({})

    def do_POST(self) -> None:  # noqa: N802
        self._log("POST")
        length = int(self.headers.get("Content-Length", "0"))
        raw = self.rfile.read(length)
        STATE["posted"].append(json.loads(raw.decode()))
        self._send({})

    def do_PUT(self) -> None:  # noqa: N802
        self._log("PUT")
        path = urlparse(self.path).path
        length = int(self.headers.get("Content-Length", "0"))
        raw = self.rfile.read(length).decode()
        STATE["puts"][path] = raw
        self._send({})


class AcsTest(unittest.TestCase):
    server: ThreadingHTTPServer
    thread: threading.Thread

    @classmethod
    def setUpClass(cls) -> None:
        cls.server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        cls.port = cls.server.server_address[1]
        cls.url = f"http://127.0.0.1:{cls.port}"
        cls.thread = threading.Thread(target=cls.server.serve_forever, daemon=True)
        cls.thread.start()

    @classmethod
    def tearDownClass(cls) -> None:
        cls.server.shutdown()
        cls.server.server_close()
        cls.thread.join(timeout=5)

    def setUp(self) -> None:
        reset_state()

    def acs(self, *args: str) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            [sys.executable, str(ACS), *args, "--url", self.url],
            capture_output=True,
            text=True,
            timeout=30,
            check=False,
        )

    def test_wait_returns_newest_device(self) -> None:
        result = self.acs("wait", "--timeout", "10")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), "dev-1")
        self.assertTrue(any(line.startswith("GET /devices/") for line in STATE["log"]))

    def test_url_before_subcommand(self) -> None:
        result = subprocess.run(
            [sys.executable, str(ACS), "--url", self.url, "list"],
            capture_output=True,
            text=True,
            timeout=30,
            check=False,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("dev-1", result.stdout)

    def test_clear_deletes_every_task(self) -> None:
        result = self.acs("clear", "--device", "dev-1")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(sorted(STATE["deleted"]), ["task-1", "task-2"])
        self.assertIn("removed 2 task(s)", result.stdout)

    def test_queue_posts_only_usbdebugging(self) -> None:
        result = self.acs("queue", "--device", "dev-1")
        self.assertEqual(result.returncode, 0, result.stderr)

        self.assertEqual(len(STATE["posted"]), 1)
        body = STATE["posted"][0]
        self.assertEqual(body["name"], "setParameterValues")
        self.assertEqual(
            body["parameterValues"],
            [["Device.JioSTB.USB.USBDebugging", True, "xsd:boolean"]],
        )
        raw = json.dumps(body)
        self.assertNotIn("FOTA", raw)
        self.assertNotIn("DebugValidityDate", raw)
        self.assertTrue(
            any(line.startswith("POST /devices/dev-1/tasks") for line in STATE["log"])
        )

    def test_queue_jhs_adds_only_validity_date(self) -> None:
        result = self.acs("queue", "--device", "dev-1", "--jhs")
        self.assertEqual(result.returncode, 0, result.stderr)

        self.assertEqual(len(STATE["posted"]), 1)
        body = STATE["posted"][0]
        self.assertEqual(body["name"], "setParameterValues")
        self.assertEqual(
            body["parameterValues"],
            [
                ["Device.JioSTB.USB.USBDebugging", True, "xsd:boolean"],
                [
                    "Device.JioSTB.USB.DebugValidityDate",
                    "2037-01-01T00:00:00.000Z",
                    "xsd:dateTime",
                ],
            ],
        )
        raw = json.dumps(body)
        self.assertNotIn("FOTA", raw)

    def test_wait_since_filters_old_devices(self) -> None:
        ok = self.acs("wait", "--timeout", "1", "--interval", "0.1", "--since", "2026-05-01T00:00:00Z")
        self.assertEqual(ok.returncode, 0, ok.stderr)
        self.assertEqual(ok.stdout.strip(), "dev-1")

        none = self.acs("wait", "--timeout", "0.2", "--interval", "0.1", "--since", "2027-01-01T00:00:00Z")
        self.assertNotEqual(none.returncode, 0)

    def test_ensure_preset_puts_provision_and_preset(self) -> None:
        result = self.acs("ensure-preset")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("preset jio-usb-debug ready", result.stdout)
        puts = STATE["puts"]
        self.assertIn("/provisions/jio-usb-debug", puts)
        self.assertIn("Device.JioSTB.USB.USBDebugging", puts["/provisions/jio-usb-debug"])
        self.assertIn("/presets/jio-usb-debug", puts)
        preset = json.loads(puts["/presets/jio-usb-debug"])
        self.assertEqual(
            preset["events"],
            {
                "0 BOOTSTRAP": True,
                "1 BOOT": True,
                "2 PERIODIC": True,
                "4 VALUE CHANGE": True,
                "6 CONNECTION REQUEST": True,
            },
        )
        self.assertEqual(preset["configurations"], [{"type": "provision", "name": "jio-usb-debug"}])


if __name__ == "__main__":
    unittest.main(verbosity=2)
