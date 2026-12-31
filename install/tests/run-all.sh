#!/usr/bin/env bash

# Runs all tests: data validation, dry-run checks, and individual script dry-runs

set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

# Ignore this machine's own profile settings so results match on every Mac.
export MACHINE_PROFILE_ENV=/dev/null
unset MACHINE_PROFILE WORKER_KEEP WORKER_KEEP_FILE WORKER_EXTERNAL_VOLUME WORKER_PROJECTS_DIR WORKER_RUNNER_FORCE WORKER_RUNNER_DENY_HOSTS

echo "========================================"
echo "  Data & Config Validation"
echo "========================================"
bash "$SCRIPT_DIR/validate-data.sh"

echo ""
echo "========================================"
echo "  Full Dry-Run Integration Test"
echo "========================================"
bash "$SCRIPT_DIR/main.sh"
bash "$SCRIPT_DIR/screen-share.sh"

echo ""
echo "========================================"
echo "  Machine Profiles (worker / coordinator)"
echo "========================================"
bash "$SCRIPT_DIR/profiles.sh"
bash "$SCRIPT_DIR/worker-tokens.sh"
bash "$SCRIPT_DIR/worker-prune.sh"
bash "$SCRIPT_DIR/aside-setup.sh"
bash "$SCRIPT_DIR/worker-runner.sh"
bash "$SCRIPT_DIR/worker-workspace.sh"
python3 -m unittest discover -s "$SCRIPT_DIR" -p 'test_worker_jobs.py' -v

echo ""
echo "========================================"
echo "  Individual Script Dry-Runs"
echo "========================================"

for test in apps npms repos shell symlinks vim gem pip mysql macos-defaults mise-setup worker-macos-defaults agent-relay; do
    test_file="$SCRIPT_DIR/$test.sh"
    if [ -f "$test_file" ]; then
        echo ""
        echo "--- $test ---"
        if bash "$test_file" >/dev/null 2>&1; then
            echo "  PASS: $test dry-run succeeded"
        else
            echo "  FAIL: $test dry-run failed"
            exit 1
        fi
    fi
done

echo ""
echo "========================================"
echo "  All tests complete"
echo "========================================"
