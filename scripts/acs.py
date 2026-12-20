#!/usr/bin/env python3
"""Small client for the local GenieACS NBI.

Used by both the Linux shell scripts and the Windows PowerShell script so the
queue logic (delete stale tasks, queue only USBDebugging) lives in one place.

    python3 scripts/acs.py wait          --url http://127.0.0.1:7557 --timeout 120 [--since 2026-12-19T15:00:00Z]
    python3 scripts/acs.py clear         --url http://127.0.0.1:7557 --device <id>
    python3 scripts/acs.py queue         --url http://127.0.0.1:7557 --device <id> [--jhs]
    python3 scripts/acs.py ensure-preset --url http://127.0.0.1:7557
    python3 scripts/acs.py list          --url http://127.0.0.1:7557

Every command prints a single useful line on success and exits non-zero on
failure, so the caller can rely on the exit status.
"""

from __future__ import annotations

import argparse
from datetime import datetime, timezone
import json
import sys
import time
import urllib.error
import urllib.parse
import urllib.request


def _request(url: str, method: str = "GET", body: object | None = None,
             timeout: int = 5, raw_body: bytes | None = None,
             content_type: str = "application/json") -> object:
    data = None
    headers = {}
    if raw_body is not None:
        data = raw_body
        headers["Content-Type"] = content_type
    elif body is not None:
        data = json.dumps(body).encode()
        headers["Content-Type"] = content_type
    req = urllib.request.Request(url, data=data, method=method, headers=headers)
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        raw = resp.read()
        if not raw:
            return None
        return json.loads(raw.decode())


def _parse_iso(ts: str | None) -> datetime | None:
    if not ts:
        return None
    text = ts.strip()
    if text.endswith("Z"):
        text = text[:-1] + "+00:00"
    try:
        dt = datetime.fromisoformat(text)
    except ValueError:
        return None
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=timezone.utc)
    return dt.astimezone(timezone.utc)


def get_devices(base: str) -> list[dict]:
    devs = _request(base + "/devices/?projection=_id,_lastInform")
    if not isinstance(devs, list):
        return []
    return [d for d in devs if d.get("_id")]


def newest_device(devs: list[dict]) -> str:
    devs = sorted(devs, key=lambda d: d.get("_lastInform") or "", reverse=True)
    return devs[0]["_id"]


def cmd_list(args: argparse.Namespace) -> int:
    devs = get_devices(args.url)
    if not devs:
        print("no devices", file=sys.stderr)
        return 1
    for d in devs:
        print(f"{d['_id']}\t{d.get('_lastInform', '')}")
    return 0


def cmd_wait(args: argparse.Namespace) -> int:
    since_dt = _parse_iso(args.since) if args.since else None
    if args.since and since_dt is None:
        print(f"invalid --since timestamp: {args.since}", file=sys.stderr)
        return 1
    deadline = time.monotonic() + args.timeout
    while True:
        try:
            devs = get_devices(args.url)
        except (urllib.error.URLError, OSError, ValueError):
            devs = []
        if since_dt is not None:
            filtered = []
            for d in devs:
                li = _parse_iso(d.get("_lastInform"))
                if li is not None and li >= since_dt:
                    filtered.append(d)
            devs = filtered
        if devs:
            print(newest_device(devs))
            return 0
        if time.monotonic() >= deadline:
            print(f"no device checked in within {args.timeout}s", file=sys.stderr)
            return 1
        time.sleep(args.interval)


def cmd_ensure_preset(args: argparse.Namespace) -> int:
    # Enable USBDebugging on the very first 0 BOOTSTRAP / 1 BOOT Inform so a
    # brand-new STB unlocks on ONE cold boot instead of two.
    provision_js = (
        "const now = Date.now();\n"
        'declare("Device.JioSTB.", {path: now});\n'
        'declare("Device.JioSTB.USB.USBDebugging", {value: now}, {value: true});\n'
    )
    _request(
        f"{args.url}/provisions/jio-usb-debug",
        method="PUT",
        raw_body=provision_js.encode("utf-8"),
        content_type="text/plain",
    )
    preset = {
        "weight": 10,
        "events": {
            "0 BOOTSTRAP": True,
            "1 BOOT": True,
            "2 PERIODIC": True,
            "4 VALUE CHANGE": True,
            "6 CONNECTION REQUEST": True,
        },
        "precondition": "",
        "configurations": [
            {
                "type": "provision",
                "name": "jio-usb-debug",
            }
        ],
    }
    _request(f"{args.url}/presets/jio-usb-debug", method="PUT", body=preset)
    print("preset jio-usb-debug ready (1-boot unlock)")
    return 0


def cmd_clear(args: argparse.Namespace) -> int:
    query = urllib.parse.quote(json.dumps({"device": args.device}))
    tasks = _request(f"{args.url}/tasks/?query={query}") or []
    if not isinstance(tasks, list):
        tasks = []
    for task in tasks:
        _request(f"{args.url}/tasks/{task['_id']}", method="DELETE")
    print(f"removed {len(tasks)} task(s)")
    return 0


def cmd_queue(args: argparse.Namespace) -> int:
    dev = urllib.parse.quote(args.device, safe="")
    values = [
        ["Device.JioSTB.USB.USBDebugging", True, "xsd:boolean"],
    ]
    message = "queued Device.JioSTB.USB.USBDebugging=true"
    if args.jhs:
        # JHS boxes with an expired USB.DebugValidityDate ignore USBDebugging
        # until the validity date is extended (opt-in after user approval).
        values.append(
            ["Device.JioSTB.USB.DebugValidityDate", "2037-01-01T00:00:00.000Z", "xsd:dateTime"]
        )
        message += " + Device.JioSTB.USB.DebugValidityDate=2037-01-01T00:00:00.000Z"
    body = {
        "name": "setParameterValues",
        "parameterValues": values,
    }
    _request(f"{args.url}/devices/{dev}/tasks", method="POST", body=body)
    print(message)
    return 0


def build_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(description=__doc__,
                                formatter_class=argparse.RawDescriptionHelpFormatter)
    # --url works before or after the subcommand. The subparser version uses
    # SUPPRESS so it does not overwrite a value already given before it.
    common = argparse.ArgumentParser(add_help=False)
    common.add_argument("--url", default=argparse.SUPPRESS,
                        help="GenieACS NBI base URL")
    p.add_argument("--url", default="http://127.0.0.1:7557",
                   help="GenieACS NBI base URL (default: %(default)s)")
    sub = p.add_subparsers(dest="command", required=True)

    w = sub.add_parser("wait", parents=[common],
                       help="wait for a box to check in and print its id")
    w.add_argument("--timeout", type=int, default=120)
    w.add_argument("--interval", type=float, default=3)
    w.add_argument("--since", default=None,
                   help="ignore devices whose _lastInform is older than this ISO UTC timestamp")
    w.set_defaults(func=cmd_wait)

    c = sub.add_parser("clear", parents=[common],
                       help="delete every queued task for a box")
    c.add_argument("--device", required=True)
    c.set_defaults(func=cmd_clear)

    q = sub.add_parser("queue", parents=[common],
                       help="queue only USBDebugging=true (plus DebugValidityDate with --jhs)")
    q.add_argument("--device", required=True)
    q.add_argument("--jhs", action="store_true",
                   help="also set USB.DebugValidityDate=2037-01-01T00:00:00.000Z "
                        "(JHS boxes whose validity date expired; ask the user first)")
    q.set_defaults(func=cmd_queue)

    ep = sub.add_parser("ensure-preset", parents=[common],
                        help="install the 1-boot USBDebugging provision and preset")
    ep.set_defaults(func=cmd_ensure_preset)

    l = sub.add_parser("list", parents=[common], help="list known boxes")
    l.set_defaults(func=cmd_list)
    return p


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    try:
        return args.func(args)
    except urllib.error.HTTPError as exc:
        print(f"GenieACS returned HTTP {exc.code} for {exc.url}", file=sys.stderr)
        return 1
    except urllib.error.URLError as exc:
        print(f"GenieACS is not reachable at {args.url}: {exc.reason}", file=sys.stderr)
        return 1
    except (OSError, ValueError) as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
