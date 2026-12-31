#!/usr/bin/env python3
"""Render worker plists only. Does not bootstrap, run, or enable any job."""
import argparse
import plistlib
import sys
from pathlib import Path


def definitions(home, python, volume, volume_uuid, op, token_ref, endpoint):
    home = Path(home)
    base = home / ".local/lib/worker-jobs"
    state = home / ".local/state/configuration-files/worker-jobs"
    logs = home / "Library/Logs"
    common = {"RunAtLoad": False, "ProcessType": "Background",
              "EnvironmentVariables": {"HOME": str(home),
                  "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"}}
    cleanup = dict(common, Label="com.khaliqgant.worker-cache-cleanup",
                   ProgramArguments=[python, str(base / "worker_cleanup.py"),
                       "--volume", volume, "--volume-uuid", volume_uuid,
                       "--state-dir", str(state), "--apply"],
                   StartCalendarInterval={"Weekday": 0, "Hour": 4, "Minute": 15},
                   StandardOutPath=str(logs / "worker-cache-cleanup.log"),
                   StandardErrorPath=str(logs / "worker-cache-cleanup.log"))
    watchdog = dict(common, Label="com.khaliqgant.worker-shell-watchdog",
                    ProgramArguments=[python, str(base / "worker_watchdog.py"),
                        "--state-dir", str(state), "--op", op, "--token-ref", token_ref,
                        "--endpoint", endpoint, "--to", "infragrok"],
                    StartInterval=300,
                    StandardOutPath=str(logs / "worker-shell-watchdog.log"),
                    StandardErrorPath=str(logs / "worker-shell-watchdog.log"))
    return cleanup, watchdog


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--home", required=True)
    p.add_argument("--python", required=True)
    p.add_argument("--volume", required=True)
    p.add_argument("--volume-uuid", required=True)
    p.add_argument("--op", required=True)
    p.add_argument("--token-ref", required=True)
    p.add_argument("--endpoint", default="https://armadillo.agentrelay.com/v1/dm")
    p.add_argument("--output", type=Path, required=True)
    args = p.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    for job in definitions(args.home, args.python, args.volume, args.volume_uuid,
                           args.op, args.token_ref, args.endpoint):
        (args.output / (job["Label"] + ".plist")).write_bytes(plistlib.dumps(job))
    return 0


if __name__ == "__main__":
    sys.exit(main())
