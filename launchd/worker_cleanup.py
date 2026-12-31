#!/usr/bin/env python3
"""Conservative cache-only cleanup. Default is a fully checked dry run."""
import argparse
import contextlib
import os
import plistlib
import stat
import sys
import time
from pathlib import Path

from worker_common import Refuse, checked, lock, log

# Exact, case-sensitive basenames only. No glob, arbitrary path or env additions.
ALLOWLIST = frozenset({"node_modules", "DerivedData", "target", ".build", ".next"})
MIN_AGE = 10 * 24 * 60 * 60
DIR_FLAGS = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW


def protected(name):
    name = name.casefold()
    return name.startswith("report") or "evidence" in name


def identity(info):
    return (info.st_dev, info.st_ino, info.st_mode, info.st_size,
            info.st_mtime_ns, info.st_ctime_ns, info.st_nlink)


@contextlib.contextmanager
def open_dir(path):
    """Open every ancestor without following symlinks, including mount parents."""
    path = Path(path)
    if not path.is_absolute() or ".." in path.parts:
        raise Refuse("path must be absolute without parent traversal")
    fd = os.open("/", DIR_FLAGS)
    try:
        for name in path.parts[1:]:
            new = os.open(name, DIR_FLAGS, dir_fd=fd)
            os.close(fd)
            fd = new
        yield fd
    finally:
        os.close(fd)


def verify_mount(volume, expected_uuid):
    if sys.platform != "darwin" or not expected_uuid:
        raise Refuse("macOS and an explicit expected volume UUID are required")
    with open_dir(volume) as fd:
        info = os.fstat(fd)
    if not os.path.ismount(volume) or info.st_dev == os.stat(volume.parent).st_dev:
        raise Refuse("expected volume is not a distinct mount")
    disk = plistlib.loads(checked(["/usr/sbin/diskutil", "info", "-plist", str(volume)]))
    if (disk.get("MountPoint") != str(volume) or disk.get("Internal") is not False
            or disk.get("VolumeUUID", "").casefold() != expected_uuid.casefold()):
        raise Refuse("mount path, external status or volume UUID did not match")
    return info.st_dev, info.st_ino


def git(root, *args):
    env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
    env.update(GIT_OPTIONAL_LOCKS="0", GIT_TERMINAL_PROMPT="0", GIT_NO_LAZY_FETCH="1", LC_ALL="C")
    return checked(["/usr/bin/git", "--no-optional-locks", "-c", "core.fsmonitor=false",
                    "-C", str(root), *args], env=env)


def scan(root, device, metadata=False):
    """Return a no-follow stat inventory, including ignored/untracked files.

    Metadata belongs to the worktree's git directory; it is read only and never
    a deletion root. Callers also require it to be on the validated filesystem.
    """
    result = {}
    with open_dir(root) as fd:
        def visit(current, rel):
            info = os.fstat(current)
            if info.st_dev != device:
                raise Refuse("filesystem boundary")
            result[rel] = identity(info)
            names = os.listdir(current)
            if rel and ".git" in names and not metadata:
                raise Refuse("nested repository or worktree")
            if {"HEAD", "objects", "refs"}.issubset(names) and not metadata:
                raise Refuse("nested bare repository")
            for name in names:
                # The root .git is inspected separately without modifying it.
                if not rel and name == ".git" and not metadata:
                    result[name] = identity(os.stat(name, dir_fd=current, follow_symlinks=False))
                    continue
                item = f"{rel}/{name}" if rel else name
                info = os.stat(name, dir_fd=current, follow_symlinks=False)
                if info.st_dev != device:
                    raise Refuse("filesystem boundary")
                if not (stat.S_ISDIR(info.st_mode) or stat.S_ISREG(info.st_mode)
                        or stat.S_ISLNK(info.st_mode)):
                    raise Refuse("special file")
                if metadata and stat.S_ISLNK(info.st_mode):
                    raise Refuse("symlink in git metadata")
                if stat.S_ISDIR(info.st_mode):
                    child = os.open(name, DIR_FLAGS, dir_fd=current)
                    try:
                        if identity(os.fstat(child)) != identity(info):
                            raise Refuse("directory changed during scan")
                        visit(child, item)
                    finally:
                        os.close(child)
                else:
                    result[item] = identity(info)
            if identity(os.fstat(current)) != result[rel]:
                raise Refuse("directory changed during scan")
        visit(fd, "")
    return result


def processes_idle(root, command=checked):
    """All processes, not just this user's. Missing visibility fails closed.

    A PID present both before and after lsof must have an lsof record. This
    deliberately rejects restricted/TCC-filtered views instead of assuming idle.
    """
    # lsof may escape these bytes even in its NUL-delimited format. Do not
    # mistake an escaped active cwd for an unrelated path. Such roots are kept.
    if any(c < 32 or c >= 127 or c == 92 for c in os.fsencode(root)):
        raise Refuse("worktree name cannot be compared unambiguously with lsof")
    def pids():
        raw = command(["/bin/ps", "-axo", "pid="])
        values = {int(n) for n in raw.split()}
        if not values or os.getpid() not in values:
            raise Refuse("incomplete process table")
        return values - {0}
    before = pids()
    fields = command(["/usr/sbin/lsof", "-nP", "-F0pn"])
    after = pids()
    seen = set()
    prefix = os.fsencode(root)
    for field in fields.split(b"\0"):
        field = field.lstrip(b"\n")
        if field.startswith(b"p"):
            seen.add(int(field[1:]))
        elif field.startswith(b"n"):
            name = field[1:]
            if name == prefix or name.startswith(prefix + b"/"):
                raise Refuse("worktree has an open file, mapping or working directory")
    if not (before & after).issubset(seen):
        raise Refuse("cannot inspect every running process")


def snapshot(root, device, now):
    with open_dir(root) as fd:
        marker = os.stat(".git", dir_fd=fd, follow_symlinks=False)
        if not (stat.S_ISDIR(marker.st_mode) or stat.S_ISREG(marker.st_mode)):
            raise Refuse("git marker is not a regular file or directory")
    if git(root, "rev-parse", "--is-inside-work-tree") != b"true\n":
        raise Refuse("not a worktree")
    top = git(root, "rev-parse", "--show-toplevel").removesuffix(b"\n")
    if top != os.fsencode(root):
        raise Refuse("git worktree root does not match")
    # All reachable commits, not just HEAD; backdated commits also update refs.
    commits = git(root, "log", "--all", "--format=%ct").splitlines()
    if not commits or max(map(int, commits)) > now - MIN_AGE:
        raise Refuse("recent commit or no commit history")
    tracked = set(git(root, "ls-files", "--cached", "-z").split(b"\0")) - {b""}
    # Unmerged/index errors and Git status failures also fail closed. Old dirty
    # source files are preserved; only a candidate containing tracked paths fails.
    git(root, "status", "--porcelain=v1", "-z", "--untracked-files=no")
    trees = []
    for option in ("--absolute-git-dir", "--git-common-dir"):
        path = Path(os.fsdecode(git(root, "rev-parse", option).removesuffix(b"\n")))
        if not path.is_absolute():
            path = root / path
        # absolute lexical normalization; open_dir rejects symlink ancestors.
        path = Path(os.path.abspath(path))
        with open_dir(path) as fd:
            dev = os.fstat(fd).st_dev
        if dev != device:
            raise Refuse("git metadata is on another filesystem")
        data = scan(path, dev, metadata=True)
        if any(p.endswith(".lock") or Path(p).name == "locked" for p in data):
            raise Refuse("git lock present")
        trees.append(data)
    data = scan(root, device)
    for tree in [data, *trees]:
        if any(max(s[4], s[5]) / 1e9 > now - MIN_AGE for s in tree.values()):
            raise Refuse("file or git metadata changed within ten days")
    return data, trees, tracked, commits


def candidates(data):
    selected = []
    for rel in sorted(data, key=lambda p: (p.count("/"), p)):
        path = Path(rel)
        if path.name in ALLOWLIST and not any(rel.startswith(p + "/") for p in selected):
            selected.append(rel)
    return selected


def candidate_safe(rel, data, tracked):
    prefix = rel + "/"
    names = [p for p in data if p == rel or p.startswith(prefix)]
    if not stat.S_ISDIR(data[rel][2]):
        raise Refuse("allowlisted name is not a real directory")
    if any(protected(part) for p in names for part in Path(p).parts):
        raise Refuse("reports or evidence preserved")
    if any(os.fsencode(rel) == p or p.startswith(os.fsencode(prefix)) for p in tracked):
        raise Refuse("candidate contains tracked git files")
    if any(Path(p).name == ".git" for p in names):
        raise Refuse("candidate contains a repository")


def remove_candidate(root, rel, expected, device):
    """Descriptor-relative, no-follow removal; never shutil/rm or path traversal."""
    path = root / rel
    if Path(rel).name not in ALLOWLIST or ".." in Path(rel).parts:
        raise Refuse("not an allowlisted candidate")
    with open_dir(path.parent) as parent:
        def remove(parent_fd, name, item):
            info = os.stat(name, dir_fd=parent_fd, follow_symlinks=False)
            if info.st_dev != device or identity(info) != expected[item]:
                raise Refuse("entry changed immediately before removal")
            if stat.S_ISDIR(info.st_mode):
                fd = os.open(name, DIR_FLAGS, dir_fd=parent_fd)
                try:
                    if identity(os.fstat(fd)) != expected[item]:
                        raise Refuse("directory replaced")
                    names = os.listdir(fd)
                    wanted = {Path(p).name for p in expected if str(Path(p).parent) == item}
                    if set(names) != wanted:
                        raise Refuse("directory contents changed")
                    for child in names:
                        remove(fd, child, item + "/" + child)
                    current = os.stat(name, dir_fd=parent_fd, follow_symlinks=False)
                    if (current.st_dev, current.st_ino) != (info.st_dev, info.st_ino):
                        raise Refuse("directory replaced before rmdir")
                    os.rmdir(name, dir_fd=parent_fd)
                finally:
                    os.close(fd)
            else:
                os.unlink(name, dir_fd=parent_fd)
            log("removed", root / item)
        remove(parent, path.name, rel)


def discover(volume, device):
    """Walk only the validated mount, pruning worktrees and symlink directories."""
    def visit(path):
        try:
            with open_dir(path) as fd:
                if os.fstat(fd).st_dev != device:
                    log("skipped", path, "filesystem boundary")
                    return
                names = os.listdir(fd)
                entries = [(name, os.stat(name, dir_fd=fd, follow_symlinks=False)) for name in names]
            # Close our traversal descriptors before yielding: otherwise lsof
            # would correctly see the cleaner itself using every worktree.
            if ".git" in names:
                yield path
                return
            if {"HEAD", "objects", "refs"}.issubset(names):
                log("skipped", path, "bare repository")
                return
            for name, info in entries:
                child = path / name
                if protected(name) or stat.S_ISLNK(info.st_mode):
                    log("skipped", child, "protected name or symlink")
                elif stat.S_ISDIR(info.st_mode):
                    yield from visit(child)
        except (OSError, Refuse) as exc:
            log("skipped", path, type(exc).__name__)
    yield from visit(volume)


def clean(volume, uuid, apply=False, mount_check=verify_mount, idle=processes_idle,
          now=time.time):
    mounted = mount_check(volume, uuid)
    for root in discover(volume, mounted[0]):
        try:
            initial = snapshot(root, mounted[0], now())
            paths = candidates(initial[0])
            for rel in paths:
                try:
                    candidate_safe(rel, initial[0], initial[2])
                    idle(root)
                    # Mount identity, age, git index, every file and process view
                    # are checked again for EACH deletion, even during dry runs.
                    if mount_check(volume, uuid) != mounted:
                        raise Refuse("mount changed during run")
                    latest = snapshot(root, mounted[0], now())
                    if latest != initial:
                        raise Refuse("worktree changed during run")
                    idle(root)
                    if apply:
                        remove_candidate(root, rel, latest[0], mounted[0])
                        # Our removal changes directory ctimes: defer the other
                        # candidates until a later run rather than relax age rules.
                        for remaining in paths[paths.index(rel) + 1:]:
                            log("skipped", root / remaining, "worktree changed by this cleanup")
                        break
                    log("would-remove", root / rel)
                except (OSError, ValueError, Refuse) as exc:
                    log("skipped-or-failed", root / rel,
                        str(exc) if isinstance(exc, Refuse) else type(exc).__name__)
        except (OSError, ValueError, Refuse) as exc:
            log("skipped", root, str(exc) if isinstance(exc, Refuse) else type(exc).__name__)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--volume", type=Path, default=Path("/Volumes/T7"))
    parser.add_argument("--volume-uuid", required=True)
    parser.add_argument("--state-dir", type=Path, required=True)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--apply", action="store_true")
    mode.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()
    try:
        with lock(args.state_dir / "cleanup.lock"):
            clean(args.volume, args.volume_uuid, args.apply)
        return 0
    except (OSError, ValueError, Refuse) as exc:
        log("refused", args.volume, str(exc) if isinstance(exc, Refuse) else type(exc).__name__)
        return 1


if __name__ == "__main__":
    sys.exit(main())
