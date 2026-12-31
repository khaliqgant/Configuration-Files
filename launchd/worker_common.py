"""Small stdlib-only helpers shared by the worker jobs (Python 3.13)."""
import contextlib
import datetime
import fcntl
import json
import os
import selectors
import signal
import time
from pathlib import Path


class Refuse(RuntimeError):
    """A failed safety check; messages must never contain subprocess output."""


def log(event, path=None, reason=None):
    record = {"time": datetime.datetime.now(datetime.timezone.utc).isoformat(),
              "event": event}
    if path is not None:
        record["path"] = os.fspath(path)
    if reason is not None:
        record["reason"] = reason
    print(json.dumps(record, ensure_ascii=True), flush=True)


@contextlib.contextmanager
def lock(path):
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    fd = os.open(path, os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
    try:
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise Refuse("another run holds the lock") from None
        yield
    finally:
        os.close(fd)


def save_json(path, value):
    path = Path(path)
    temp = path.with_suffix(".new")
    fd = os.open(temp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC | os.O_NOFOLLOW, 0o600)
    with os.fdopen(fd, "w") as stream:
        json.dump(value, stream)
        stream.flush()
        os.fsync(stream.fileno())
    os.replace(temp, path)


def run(argv, timeout=30, env=None, limit=64 * 1024 * 1024):
    """No shell; deadline includes exec. Never block waiting for a killed child.

    fork rather than Popen/posix_spawn keeps the supervisor out of a stalled
    exec/startup path. Pipes keep even op output entirely in memory. Only the
    process group created here is signalled; no unrelated processes are touched.
    """
    pipes = [os.pipe(), os.pipe()]
    pid = os.fork()
    if pid == 0:
        try:
            os.setsid()
            for dest, (reader, writer) in zip((1, 2), pipes):
                os.close(reader)
                os.dup2(writer, dest)
                os.close(writer)
            null = os.open(os.devnull, os.O_RDONLY)
            os.dup2(null, 0)
            os.close(null)
            os.execvpe(argv[0], argv, os.environ if env is None else env)
        except BaseException:
            os._exit(127)
    output = [bytearray(), bytearray()]
    deadline = time.monotonic() + timeout
    status = None
    selector = selectors.DefaultSelector()
    try:
        for i, (reader, writer) in enumerate(pipes):
            os.close(writer)
            os.set_blocking(reader, False)
            selector.register(reader, selectors.EVENT_READ, i)
        while status is None or selector.get_map():
            if time.monotonic() >= deadline:
                raise Refuse("command timed out")
            for key, _ in selector.select(min(0.05, max(0, deadline - time.monotonic()))):
                data = os.read(key.fd, 65536)
                if not data:
                    selector.unregister(key.fd)
                else:
                    output[key.data].extend(data)
                    if sum(map(len, output)) > limit:
                        raise Refuse("command output limit exceeded")
            if status is None:
                got, value = os.waitpid(pid, os.WNOHANG)
                if got:
                    status = os.waitstatus_to_exitcode(value)
        return status, bytes(output[0]), bytes(output[1])
    finally:
        # Also dispose of descendants left behind after a successful probe.
        try:
            os.killpg(pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        if status is None:
            try:
                os.kill(pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            os.waitpid(pid, os.WNOHANG)
        selector.close()
        for reader, _ in pipes:
            os.close(reader)


def checked(argv, **kwargs):
    code, out, err = run(argv, **kwargs)
    if code or err:
        raise Refuse("command failed or reported diagnostics")
    return out
