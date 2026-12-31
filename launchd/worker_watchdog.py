#!/usr/bin/env python3
"""Directly launched supervisor; only its expendable child starts a shell."""
import argparse
import json
import os
import socket
import sys
import time
import urllib.request
import uuid
from pathlib import Path

from worker_common import Refuse, checked, lock, log, run, save_json

ENDPOINTS = {"https://armadillo.agentrelay.com/v1/dm", "https://cast.agentrelay.com/v1/dm"}


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        raise Refuse("Relay redirects are refused")


def deliver(args, event):
    """Called ONLY in a bounded helper process. Never log errors or token data."""
    if args.endpoint not in ENDPOINTS or not args.token_ref.startswith("op://"):
        return False
    try:
        # No credentials on argv, in files, or in a saved CLI profile. op uses
        # the already-authorized 1Password desktop integration at runtime.
        token = checked([args.op, "read", "--no-newline", args.token_ref],
                        timeout=10, limit=16384).decode().strip()
        if not token or "\n" in token or "\r" in token:
            return False
        body = json.dumps({"to": args.to, "text": event["text"]}).encode()
        request = urllib.request.Request(args.endpoint, data=body, headers={
            "Authorization": "Bearer " + token, "Content-Type": "application/json",
            "Idempotency-Key": event["key"],
        }, method="POST")
        opener = urllib.request.build_opener(NoRedirect())
        with opener.open(request, timeout=10) as response:
            result = json.loads(response.read(65536))
            return (200 <= response.status < 300 and result.get("ok") is True
                    and bool(result.get("data", {}).get("message", {}).get("id")))
    except Exception:
        return False


def tick(state, healthy, send, host, now):
    """One durable incident at a time; retry the same body/key until accepted.

    Alert and recovery are saved BEFORE sending, and success is saved after.
    Crash-after-send retries therefore reuse Relay's server-side dedupe key.
    Pending alerts survive recovery and restarts. Flapping is capped at one new
    incident per hour; repeated failures in an incident never create more alerts.
    """
    if state.exists():
        data = json.loads(state.read_text())
    else:
        data = {"incident": None, "next_incident": 0}
    incident = data["incident"]
    if incident is None and not healthy and now >= data["next_incident"]:
        key = str(uuid.uuid4())
        incident = {"id": key, "alert_sent": False, "pending": {
            "key": key + ":alert",
            "text": f"Worker shell watchdog: {host} probe timed out or failed. Incident {key}.",
            "kind": "alert",
        }}
        data["incident"] = incident
        data["next_incident"] = now + 3600
    if incident is not None:
        if incident["alert_sent"] and healthy and incident["pending"] is None:
            incident["pending"] = {
                "key": incident["id"] + ":recovery",
                "text": f"Worker shell watchdog: {host} probe recovered. Incident {incident['id']}.",
                "kind": "recovery",
            }
        save_json(state, data)
        event = incident["pending"]
        if event:
            if send(event):
                if event["kind"] == "alert":
                    incident["alert_sent"] = True
                    incident["pending"] = None
                else:
                    data["incident"] = None
                save_json(state, data)
                log("watchdog-notice-accepted", reason=event["kind"])
            else:
                log("watchdog-notice-pending", reason="delivery failed; retry next timer tick")
    return data


def probe(command, timeout):
    try:
        code, _, _ = run(command, timeout=timeout, limit=65536)
        return code == 0
    except (OSError, Refuse):
        return False


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--state-dir", type=Path, required=True)
    parser.add_argument("--op", required=True)
    parser.add_argument("--token-ref", required=True)
    parser.add_argument("--endpoint", choices=sorted(ENDPOINTS),
                        default="https://armadillo.agentrelay.com/v1/dm")
    parser.add_argument("--to", default="infragrok")
    parser.add_argument("--timeout", type=float, default=10)
    parser.add_argument("--deliver", action="store_true", help=argparse.SUPPRESS)
    args = parser.parse_args()
    if args.timeout <= 0 or args.timeout > 60:
        parser.error("timeout must be between 0 and 60 seconds")
    if args.deliver:
        # Notification state contains no credential and is the only helper input.
        data = json.loads((args.state_dir / "watchdog.json").read_text())
        return 0 if deliver(args, data["incident"]["pending"]) else 1
    try:
        with lock(args.state_dir / "watchdog.lock"):
            healthy = probe(["/bin/zsh", "-l", "-c", "/usr/bin/true"], args.timeout)
            log("watchdog-probe", reason="ok" if healthy else "timeout-or-failure")

            def send(_event):
                # The sender (including op, DNS and HTTPS) is isolated too. A
                # tccd/network/1Password stall cannot wedge the supervisor.
                return probe([sys.executable, str(Path(__file__).absolute()),
                              *sys.argv[1:], "--deliver"], 25)

            tick(args.state_dir / "watchdog.json", healthy, send,
                 socket.gethostname().split(".")[0], time.time())
        return 0
    except (OSError, ValueError, KeyError, Refuse):
        log("watchdog-error", reason="state or lock unavailable; inspect local installation")
        return 1


if __name__ == "__main__":
    sys.exit(main())
