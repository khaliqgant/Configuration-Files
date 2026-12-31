"""No live volumes, Relay, op, launchctl or credentials. Fixtures only."""
import argparse
import contextlib
import io
import json
import os
import plistlib
import stat
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "launchd"))
import worker_cleanup as cleanup
import worker_common as common
import worker_jobs as jobs
import worker_watchdog as watchdog


class Fixtures(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix="worker-jobs-")
        self.addCleanup(self.tmp.cleanup)
        self.base = Path(self.tmp.name)
        self.volume = self.base / "T7 fixture"
        self.volume.mkdir()
        self.repo = self.volume / "work tree\nwith unusual name"
        self.repo.mkdir()
        self.env = dict(os.environ, GIT_CONFIG_GLOBAL=os.devnull,
                        GIT_CONFIG_NOSYSTEM="1", GIT_AUTHOR_NAME="Test",
                        GIT_COMMITTER_NAME="Test", GIT_AUTHOR_EMAIL="test@example.invalid",
                        GIT_COMMITTER_EMAIL="test@example.invalid",
                        GIT_AUTHOR_DATE="2020-01-01T00:00:00Z",
                        GIT_COMMITTER_DATE="2020-01-01T00:00:00Z")
        self.git("init", "-q")
        (self.repo / "source.txt").write_text("source")
        self.git("add", "source.txt")
        self.git("commit", "-qm", "fixture")
        self.cache = self.repo / "node_modules"
        self.cache.mkdir()
        (self.cache / "dependency file\n--keep").write_text("rebuildable")
        self.clock = time.time() + 11 * 86400
        self.device = self.volume.stat().st_dev
        self.mount = lambda *_: (self.device, self.volume.stat().st_ino)
        self.output = io.StringIO()
        self.quiet = contextlib.redirect_stdout(self.output)
        self.quiet.__enter__()
        self.addCleanup(self.quiet.__exit__, None, None, None)

    def git(self, *args):
        return subprocess.check_output(["git", "-C", str(self.repo), *args],
                                       env=self.env, stderr=subprocess.DEVNULL)

    def clean(self, apply=True, **kwargs):
        cleanup.clean(self.volume, "fixture-uuid", apply,
                      mount_check=kwargs.pop("mount_check", self.mount),
                      idle=kwargs.pop("idle", lambda _: None), now=lambda: self.clock, **kwargs)

    def test_old_cache_only_and_json_filename_logging(self):
        (self.repo / "REPORT-important.md").write_text("keep")
        (self.repo / "evidence.json").write_text("keep")
        (self.repo / "build").mkdir()
        self.clean()
        self.assertFalse(self.cache.exists())
        for path in ("source.txt", ".git", "REPORT-important.md", "evidence.json", "build"):
            self.assertTrue((self.repo / path).exists())
        records = [json.loads(line) for line in self.output.getvalue().splitlines()]
        self.assertEqual(len([r for r in records if r["event"] == "removed"]), 2)
        self.assertTrue(all("time" in r for r in records))

    def test_dry_run_and_explicit_allowlist(self):
        self.clean(apply=False)
        self.assertTrue(self.cache.exists())
        self.assertIn("would-remove", self.output.getvalue())
        self.assertEqual(cleanup.ALLOWLIST, {"node_modules", "DerivedData", "target", ".build", ".next"})

    def test_every_allowlisted_folder(self):
        for name in cleanup.ALLOWLIST:
            with self.subTest(name=name):
                candidate = self.repo / name
                candidate.mkdir(exist_ok=True)
                (candidate / "generated").write_text("cache")
                data = cleanup.scan(self.repo, self.device)
                cleanup.candidate_safe(name, data, {b"source.txt"})
                cleanup.remove_candidate(self.repo, name, data, self.device)
                self.assertFalse(candidate.exists())

    def test_recent_ignored_or_untracked_file_anywhere_blocks(self):
        fresh = self.repo / "not-in-git"
        fresh.write_text("working")
        os.utime(fresh, (self.clock, self.clock))
        self.clean()
        self.assertTrue(self.cache.exists())

    def test_recent_commit_blocks_even_if_files_old(self):
        env = dict(self.env, GIT_AUTHOR_DATE=str(int(self.clock)) + " +0000",
                   GIT_COMMITTER_DATE=str(int(self.clock)) + " +0000")
        subprocess.check_call(["git", "-C", str(self.repo), "commit", "--allow-empty", "-qm", "new"], env=env)
        self.clean()
        self.assertTrue(self.cache.exists())

    def test_real_ctime_prevents_backdated_files(self):
        self.clock = time.time()
        for p in (self.repo, self.cache, self.cache / "dependency file\n--keep"):
            os.utime(p, (1, 1))
        self.clean()
        self.assertTrue(self.cache.exists())

    def test_tracked_cache_content_blocks(self):
        self.git("add", "node_modules")
        self.clean()
        self.assertTrue(self.cache.exists())

    def test_reports_and_evidence_case_insensitive(self):
        for name in ("REPORT-1", "report-final", "Evidence.json", "raw-evidence.bin"):
            with self.subTest(name=name):
                path = self.cache / name
                path.write_text("preserve")
                self.clean()
                self.assertTrue(path.exists())
                path.unlink()  # owned temporary fixture only

    def test_nested_git_file_directory_and_bare_repo(self):
        marker = self.cache / ".git"
        marker.write_text("gitdir: nowhere")
        self.clean()
        self.assertTrue(marker.exists())
        marker.unlink()
        marker.mkdir()
        self.clean()
        self.assertTrue(marker.exists())
        marker.rmdir()
        for name in ("HEAD", "refs", "objects"):
            (self.cache / name).mkdir()
        self.clean()
        self.assertTrue(self.cache.exists())

    def test_symlink_contents_never_followed(self):
        outside = self.base / "outside"
        outside.mkdir()
        (outside / "important").write_text("keep")
        (self.cache / "link").symlink_to(outside, target_is_directory=True)
        self.clean()
        self.assertFalse(self.cache.exists())
        self.assertEqual((outside / "important").read_text(), "keep")

    def test_symlink_candidate_and_ancestor_refused(self):
        link = self.repo / "target"
        link.symlink_to(self.cache, target_is_directory=True)
        data = cleanup.scan(self.repo, self.device)
        with self.assertRaises(common.Refuse):
            cleanup.candidate_safe("target", data, set())
        alias = self.base / "alias"
        alias.symlink_to(self.volume, target_is_directory=True)
        with self.assertRaises(OSError):
            with cleanup.open_dir(alias / self.repo.name):
                self.fail("followed symlink")

    def test_mount_missing_wrong_or_changed_does_nothing(self):
        with self.assertRaises(common.Refuse):
            self.clean(mount_check=lambda *_: (_ for _ in ()).throw(common.Refuse("unmounted")))
        with patch.object(cleanup, "verify_mount", side_effect=common.Refuse("wrong")):
            with self.assertRaises(common.Refuse):
                cleanup.verify_mount(self.volume, "different")
        calls = iter([(self.device, 1), (self.device, 2)])
        self.clean(mount_check=lambda *_: next(calls))
        self.assertTrue(self.cache.exists())

    def test_diskutil_mount_identity_checks(self):
        disk = {"MountPoint": str(self.volume), "Internal": False, "VolumeUUID": "expected"}
        # The real directory is a fixture; only the platform/mount observations
        # are substituted. The filesystem traversal still uses real descriptors.
        parent_stat = self.volume.parent.stat()
        fake_parent = type("Stat", (), {"st_dev": parent_stat.st_dev + 1})()
        with patch.object(cleanup.sys, "platform", "darwin"), \
                patch.object(cleanup.os.path, "ismount", return_value=True), \
                patch.object(cleanup.os, "stat", return_value=fake_parent), \
                patch.object(cleanup, "checked", return_value=plistlib.dumps(disk)):
            self.assertEqual(cleanup.verify_mount(self.volume, "expected")[0], self.device)
            with self.assertRaises(common.Refuse):
                cleanup.verify_mount(self.volume, "wrong")
            disk["Internal"] = True
            with patch.object(cleanup, "checked", return_value=plistlib.dumps(disk)):
                with self.assertRaises(common.Refuse):
                    cleanup.verify_mount(self.volume, "expected")

    def test_stat_git_and_process_failures_preserve(self):
        for symbol, error in (("git", common.Refuse("git failure")),
                              ("scan", PermissionError("fixture"))):
            with self.subTest(symbol=symbol), patch.object(cleanup, symbol, side_effect=error):
                self.clean()
                self.assertTrue(self.cache.exists())
        self.clean(idle=lambda _: (_ for _ in ()).throw(common.Refuse("process unavailable")))
        self.assertTrue(self.cache.exists())

    def test_cross_filesystem_and_special_file_refused(self):
        with self.assertRaises(common.Refuse):
            cleanup.scan(self.repo, self.device + 1)
        os.mkfifo(self.cache / "pipe")
        self.clean()
        self.assertTrue(self.cache.exists())

    def test_edit_between_initial_check_and_delete(self):
        def active(_):
            os.utime(self.cache / "dependency file\n--keep", (self.clock, self.clock))
        self.clean(idle=active)
        self.assertTrue(self.cache.exists())

    def test_entry_swap_at_deletion_refused(self):
        data = cleanup.scan(self.repo, self.device)
        old = self.cache / "dependency file\n--keep"
        old.unlink()
        old.write_text("new work")
        with self.assertRaises(common.Refuse):
            cleanup.remove_candidate(self.repo, "node_modules", data, self.device)
        self.assertEqual(old.read_text(), "new work")

    def test_linked_worktree(self):
        linked = self.volume / "linked"
        self.git("worktree", "add", "-qb", "linked", str(linked))
        (linked / ".next").mkdir()
        (linked / ".next/cache").write_text("cache")
        # Run the linked checkout alone so removal in the main checkout does
        # not make shared git metadata recent in this deterministic fixture.
        with patch.object(cleanup, "discover", return_value=iter([linked])):
            self.clean()
        self.assertFalse((linked / ".next").exists())
        self.assertTrue((linked / ".git").is_file())

    def test_discovery_does_not_hold_worktree_descriptors(self):
        opened = []
        original = cleanup.open_dir
        @contextlib.contextmanager
        def observed(path):
            with original(path) as fd:
                opened.append(path)
                try:
                    yield fd
                finally:
                    opened.remove(path)
        with patch.object(cleanup, "open_dir", observed):
            for root in cleanup.discover(self.volume, self.device):
                self.assertEqual(root, self.repo)
                self.assertEqual(opened, [])

    def test_symlink_git_metadata_keeps_cache(self):
        (self.repo / ".git/unsafe-ref").symlink_to(self.base / "outside")
        self.clean()
        self.assertTrue(self.cache.exists())

    def test_ambiguous_process_path_is_kept(self):
        with self.assertRaises(common.Refuse):
            cleanup.processes_idle(self.repo, lambda _: self.fail("must refuse before lsof"))

    def test_process_visibility_and_open_paths(self):
        pid = os.getpid()
        root = Path("/Volumes/T7/ordinary")
        def command(argv):
            if argv[0].endswith("ps"):
                return f"{pid}\n42\n".encode()
            return f"p{pid}\0n/elsewhere\0\np42\0n{root}/file\0".encode()
        with self.assertRaises(common.Refuse):
            cleanup.processes_idle(root, command)
        def invisible(argv):
            return f"{pid}\n42\n".encode() if argv[0].endswith("ps") else f"p{pid}\0n/elsewhere\0".encode()
        with self.assertRaises(common.Refuse):
            cleanup.processes_idle(root, invisible)
        def idle(argv):
            return f"{pid}\n".encode() if argv[0].endswith("ps") else f"p{pid}\0n/elsewhere\0".encode()
        cleanup.processes_idle(root, idle)

    def test_new_jobs_dry_run_preserves_existing_launchagent(self):
        home = self.base / "home"
        agents = home / "Library/LaunchAgents"
        agents.mkdir(parents=True)
        existing = agents / "com.khaliqgant.aw-disk-cleanup.plist"
        existing.write_text("existing schedule must remain unchanged")
        env = dict(self.env, HOME=str(home), MACHINE_PROFILE="worker", MACHINE_PROFILE_ENV=os.devnull)
        result = subprocess.run(["bash", str(ROOT / "install/worker-jobs.sh"), "--dry-run"],
                                env=env, capture_output=True, text=True, check=True)
        self.assertIn("no enablement", result.stdout)
        self.assertEqual(existing.read_text(), "existing schedule must remain unchanged")
        self.assertEqual(list(agents.iterdir()), [existing])
        self.assertFalse((home / ".local").exists())


class WatchdogTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix="worker-watchdog-")
        self.addCleanup(self.tmp.cleanup)
        self.base = Path(self.tmp.name)
        self.state = self.base / "watchdog.json"
        self.sent = []

    def send(self, event):
        self.sent.append(dict(event))
        return True

    def test_real_hanging_shell_deadline_and_nonzero(self):
        start = time.monotonic()
        self.assertFalse(watchdog.probe(["/bin/sh", "-c", "sleep 30"], 0.15))
        self.assertLess(time.monotonic() - start, 2)
        self.assertTrue(watchdog.probe(["/usr/bin/true"], 1))
        self.assertFalse(watchdog.probe(["/bin/sh", "-c", "exit 1"], 1))
        self.assertFalse(watchdog.probe(["/no/such/probe"], 1))

    def test_dedupe_restart_recovery_and_flapping(self):
        watchdog.tick(self.state, False, self.send, "fixture", 100)
        watchdog.tick(self.state, False, self.send, "fixture", 200)
        watchdog.tick(self.state, True, self.send, "fixture", 300)
        watchdog.tick(self.state, True, self.send, "fixture", 400)
        watchdog.tick(self.state, False, self.send, "fixture", 500)
        self.assertEqual([e["kind"] for e in self.sent], ["alert", "recovery"])
        watchdog.tick(self.state, False, self.send, "fixture", 3701)
        self.assertEqual(len(self.sent), 3)

    def test_failed_delivery_retries_same_key_even_after_recovery(self):
        def fail(event):
            self.sent.append(dict(event))
            return False
        watchdog.tick(self.state, False, fail, "fixture", 100)
        watchdog.tick(self.state, True, fail, "fixture", 200)
        watchdog.tick(self.state, True, self.send, "fixture", 300)
        self.assertEqual(self.sent[0], self.sent[1])
        self.assertEqual(self.sent[1], self.sent[2])
        watchdog.tick(self.state, True, self.send, "fixture", 400)
        self.assertEqual(self.sent[-1]["kind"], "recovery")

    def test_crash_after_acceptance_replays_same_notification(self):
        def crash(event):
            self.sent.append(dict(event))
            raise RuntimeError("simulated crash after remote acceptance")
        with self.assertRaises(RuntimeError):
            watchdog.tick(self.state, False, crash, "fixture", 100)
        watchdog.tick(self.state, False, self.send, "fixture", 200)
        self.assertEqual(self.sent[0], self.sent[1])

    def test_lock_excludes_overlapping_runs_and_releases(self):
        path = self.base / "job.lock"
        with common.lock(path):
            with self.assertRaises(common.Refuse):
                with common.lock(path):
                    self.fail("overlap")
        with common.lock(path):
            pass

    def test_relay_request_runtime_op_and_no_token_persistence(self):
        args = argparse.Namespace(endpoint="https://armadillo.agentrelay.com/v1/dm",
                                  token_ref="op://Fixture/Watchdog/token", op="/fixture/op", to="infragrok")
        event = {"text": "fixture notice", "key": "stable-fixture-key"}
        response = unittest.mock.MagicMock()
        response.__enter__.return_value = response
        response.status = 200
        response.read.return_value = b'{"ok":true,"data":{"message":{"id":"fixture"}}}'
        opener = unittest.mock.MagicMock()
        opener.open.return_value = response
        with patch.object(watchdog, "checked", return_value=b"fixture-not-a-credential") as op, \
                patch.object(watchdog.urllib.request, "build_opener", return_value=opener):
            self.assertTrue(watchdog.deliver(args, event))
            self.assertEqual(op.call_args.args[0], ["/fixture/op", "read", "--no-newline", args.token_ref])
            request = opener.open.call_args.args[0]
            self.assertEqual(request.get_header("Idempotency-key"), event["key"])
            self.assertEqual(json.loads(request.data), {"to": "infragrok", "text": event["text"]})
        self.assertEqual(list(self.base.iterdir()), [])
        with self.assertRaises(common.Refuse):
            watchdog.NoRedirect().redirect_request(None)
        args.endpoint = "http://untrusted.invalid/v1/dm"
        self.assertFalse(watchdog.deliver(args, event))

    def test_invalid_receipt_and_op_failures_remain_pending(self):
        args = argparse.Namespace(endpoint="https://armadillo.agentrelay.com/v1/dm",
                                  token_ref="op://Fixture/Watchdog/token", op="/fixture/op", to="infragrok")
        with patch.object(watchdog, "checked", side_effect=common.Refuse("op timeout")):
            self.assertFalse(watchdog.deliver(args, {"text": "fixture", "key": "x"}))

    def test_plists_direct_supervisor_and_schedules(self):
        cleanup_job, watchdog_job = jobs.definitions(self.base / "home & space", "/opt/homebrew/bin/python3.13",
            "/Volumes/T7", "fixture-uuid", "/opt/homebrew/bin/op", "op://Fixture/Watchdog/token",
            "https://armadillo.agentrelay.com/v1/dm")
        for job in (cleanup_job, watchdog_job):
            self.assertEqual(plistlib.loads(plistlib.dumps(job)), job)
            self.assertEqual(job["ProgramArguments"][0], "/opt/homebrew/bin/python3.13")
            self.assertFalse(job["RunAtLoad"])
        self.assertEqual(cleanup_job["StartCalendarInterval"]["Weekday"], 0)
        self.assertEqual(watchdog_job["StartInterval"], 300)


if __name__ == "__main__":
    unittest.main()
